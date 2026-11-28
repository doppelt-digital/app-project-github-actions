require 'net/http'
require 'uri'
require 'json'

# Explicit read-back checks are part of publishing, not best-effort logging.
class MainPathInternalTestFlight
  def initialize(api:, bundle_id:, emails:, group_name: 'MainPath Internal')
    @api, @bundle_id, @emails, @group_name = api, bundle_id, emails, group_name
    raise 'At least one internal TestFlight tester is required' if emails.empty?
  end

  def list(path, query = {})
    url = path + (query.empty? ? '' : '?' + URI.encode_www_form(query))
    rows = []
    loop do
      response = @api.call('GET', url, nil)
      rows.concat(response.fetch('data'))
      url = response.dig('links', 'next')
      break unless url
      uri = URI(url)
      raise 'Unexpected Apple pagination host' if uri.host && uri.host != 'api.appstoreconnect.apple.com'
      url = uri.request_uri
    end
    rows
  end

  def distribute(version:, build_number:)
    app = list('/v1/apps', 'filter[bundleId]' => @bundle_id).find { |x| x.dig('attributes', 'bundleId') == @bundle_id }
    raise 'Selected App Store Connect app was not found' unless app
    app_id = app.fetch('id')
    prerelease = list('/v1/preReleaseVersions', 'filter[app]' => app_id, 'filter[version]' => version, 'filter[platform]' => 'IOS').first
    raise 'Uploaded TestFlight version was not found' unless prerelease
    build = list('/v1/builds', 'filter[app]' => app_id, 'filter[preReleaseVersion]' => prerelease.fetch('id'), 'filter[version]' => build_number).find do |x|
      x.dig('attributes', 'version') == build_number && x.dig('attributes', 'processingState') == 'VALID' && !x.dig('attributes', 'expired')
    end
    raise 'Exact uploaded TestFlight build is not valid' unless build
    groups = list("/v1/apps/#{app_id}/betaGroups", 'limit' => 200)
    group = groups.find { |x| x.dig('attributes', 'name') == @group_name }
    if group
      raise 'Configured TestFlight group must be internal' unless group.dig('attributes', 'isInternalGroup')
    else
      group = @api.call('POST', '/v1/betaGroups', { data: {
        type: 'betaGroups', attributes: { name: @group_name, isInternalGroup: true, publicLinkEnabled: false },
        relationships: { app: { data: { type: 'apps', id: app_id } } }
      } }).fetch('data')
    end
    group_id = group.fetch('id')
    users = list('/v1/users', 'limit' => 200)
    @emails.each do |email|
      account = users.find { |x| x.dig('attributes', 'username').to_s.downcase == email.downcase }
      roles = account&.dig('attributes', 'roles') || []
      raise "#{email} is not an eligible internal App Store Connect user" if (roles & %w[ACCOUNT_HOLDER ADMIN APP_MANAGER DEVELOPER MARKETING]).empty?
      tester = list('/v1/betaTesters', 'filter[email]' => email).first
      unless tester
        tester = @api.call('POST', '/v1/betaTesters', { data: {
          type: 'betaTesters', attributes: { email: email, firstName: account.dig('attributes', 'firstName'), lastName: account.dig('attributes', 'lastName') },
          relationships: { betaGroups: { data: [{ type: 'betaGroups', id: group_id }] } }
        } }).fetch('data')
      end
      members = list("/v1/betaGroups/#{group_id}/betaTesters", 'limit' => 200)
      unless members.any? { |x| x.fetch('id') == tester.fetch('id') }
        @api.call('POST', "/v1/betaGroups/#{group_id}/relationships/betaTesters", { data: [{ type: 'betaTesters', id: tester.fetch('id') }] })
      end
    end
    builds = list("/v1/betaGroups/#{group_id}/builds", 'limit' => 200)
    unless builds.any? { |x| x.fetch('id') == build.fetch('id') }
      @api.call('POST', "/v1/betaGroups/#{group_id}/relationships/builds", { data: [{ type: 'builds', id: build.fetch('id') }] })
    end
    assigned = list("/v1/betaGroups/#{group_id}/builds", 'limit' => 200)
    members = list("/v1/betaGroups/#{group_id}/betaTesters", 'limit' => 200)
    raise 'TestFlight build assignment was not confirmed by Apple' unless assigned.any? { |x| x.fetch('id') == build.fetch('id') }
    @emails.each do |email|
      tester = members.find { |x| x.dig('attributes', 'email').to_s.downcase == email.downcase }
      raise "Apple did not confirm the TestFlight tester #{email}" unless tester
      scoped = list('/v1/betaTesters', 'filter[email]' => email, 'filter[apps]' => app_id).find { |x| x.fetch('id') == tester.fetch('id') }
      state = scoped&.dig('attributes', 'state')
      unless %w[INVITED ACCEPTED INSTALLED].include?(state)
        @api.call('POST', '/v1/betaTesterInvitations', { data: {
          type: 'betaTesterInvitations', relationships: {
            app: { data: { type: 'apps', id: app_id } },
            betaTester: { data: { type: 'betaTesters', id: tester.fetch('id') } }
          }
        } })
      end
      confirmed = list('/v1/betaTesters', 'filter[email]' => email, 'filter[apps]' => app_id).find { |x| x.fetch('id') == tester.fetch('id') }
      unless %w[INVITED ACCEPTED INSTALLED].include?(confirmed&.dig('attributes', 'state'))
        raise "Apple did not confirm the invitation state for #{email}"
      end
    end
    { app_id: app_id, build_id: build.fetch('id'), version: version, build_number: build_number, group_id: group_id, testers: @emails }
  end
end

def mainpath_apple_api(api_key)
  token = Spaceship::ConnectAPI::Token.create(**api_key)
  lambda do |method, path, body|
    raise 'Unexpected Apple API path' unless path.start_with?('/v1/') && !path.start_with?('//')
    uri = URI('https://api.appstoreconnect.apple.com' + path)
    request = Net::HTTP.const_get(method.capitalize).new(uri)
    request['Authorization'] = 'Bearer ' + token.text
    request['Content-Type'] = 'application/json'
    request.body = JSON.generate(body) if body
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 20, read_timeout: 60) { |http| http.request(request) }
    unless response.code.to_i.between?(200, 299)
      details = JSON.parse(response.body).fetch('errors', []).map { |e| [e['code'], e['detail']].compact.join(': ') }.join('; ')
      raise "Apple #{method} #{uri.path} failed (#{response.code}): #{details}"
    end
    response.body.to_s.empty? ? {} : JSON.parse(response.body)
  end
end
