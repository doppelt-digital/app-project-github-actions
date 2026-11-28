require 'minitest/autorun'
require_relative 'testflight'

class InternalTestFlightTest < Minitest::Test
  def setup
    @group = nil
    @tester = nil
    @builds = []
    @members = []
    @writes = []
    @roles = ['ADMIN']
    @valid_build = true
    @invitation_state = 'NOT_INVITED'
    @api = lambda do |method, url, body|
      path = URI(url).path
      if method == 'GET'
        data = case path
               when '/v1/apps' then [{ 'id' => 'app', 'attributes' => { 'bundleId' => 'de.startplatz.connect' } }]
               when '/v1/preReleaseVersions' then [{ 'id' => 'pre' }]
               when '/v1/builds' then @valid_build ? [{ 'id' => 'build', 'attributes' => { 'version' => '6', 'processingState' => 'VALID', 'expired' => false } }] : []
               when '/v1/apps/app/betaGroups' then @group ? [@group] : []
               when '/v1/users' then [{ 'id' => 'user', 'attributes' => { 'username' => 'robin@example.invalid', 'roles' => @roles, 'firstName' => 'Robin', 'lastName' => 'Example' } }]
               when '/v1/betaTesters'
                 if @tester
                   scoped = URI.decode_www_form(URI(url).query || '').to_h['filter[apps]'] == 'app'
                   [@tester.merge('attributes' => @tester['attributes'].merge('state' => scoped ? @invitation_state : nil))]
                 else
                   []
                 end
               when '/v1/betaGroups/group/betaTesters' then @members
               when '/v1/betaGroups/group/builds' then @builds
               else raise "Unexpected read #{path}"
               end
        { 'data' => data }
      else
        @writes << [method, path, body]
        case path
        when '/v1/betaGroups'
          @group = { 'id' => 'group', 'attributes' => { 'name' => 'MainPath Internal', 'isInternalGroup' => true } }
          { 'data' => @group }
        when '/v1/betaTesters'
          @tester = { 'id' => 'tester', 'attributes' => { 'email' => 'robin@example.invalid', 'state' => nil } }
          @members << @tester
          { 'data' => @tester }
        when '/v1/betaGroups/group/relationships/builds'
          @builds << { 'id' => 'build' }
          {}
        when '/v1/betaTesterInvitations'
          @invitation_state = 'INVITED'
          {}
        else raise "Unexpected write #{path}"
        end
      end
    end
  end

  def distribute
    MainPathInternalTestFlight.new(api: @api, bundle_id: 'de.startplatz.connect', emails: ['robin@example.invalid']).distribute(version: '1.0.4', build_number: '6')
  end

  def test_creates_internal_group_assigns_exact_build_and_confirms_invitation
    result = distribute
    assert_equal 'build', result[:build_id]
    assert_equal ['robin@example.invalid'], result[:testers]
    assert_equal 'INVITED', @invitation_state
    group_request = @writes.find { |_, path, _| path == '/v1/betaGroups' }.last
    assert_equal true, group_request.dig(:data, :attributes, :isInternalGroup)
    assert_equal false, group_request.dig(:data, :attributes, :publicLinkEnabled)
  end

  def test_existing_invited_tester_and_assigned_build_are_not_recreated_or_reinvited
    distribute
    @writes.clear
    distribute
    assert_empty @writes
  end

  def test_missing_team_role_is_a_hard_failure
    @roles = ['SALES']
    assert_match(/eligible internal/, assert_raises(RuntimeError) { distribute }.message)
    refute @writes.any? { |_, path, _| path == '/v1/betaTesters' }
  end

  def test_different_or_invalid_build_cannot_be_distributed
    @valid_build = false
    assert_match(/not valid/, assert_raises(RuntimeError) { distribute }.message)
    assert_empty @writes
  end

  def test_external_group_with_same_name_cannot_be_used_for_internal_distribution
    @group = { 'id' => 'group', 'attributes' => { 'name' => 'MainPath Internal', 'isInternalGroup' => false } }
    assert_match(/must be internal/, assert_raises(RuntimeError) { distribute }.message)
    assert_empty @writes
  end
end
