"""Use a short-lived GitHub OIDC token; never print it or persist server keys."""
import json
import os
import re
import time
import urllib.parse
import urllib.request


def request(url, token, body=None):
    req = urllib.request.Request(url, headers={
        'Authorization': 'Bearer ' + token,
        'Content-Type': 'application/json',
    }, data=json.dumps(body).encode() if body is not None else None)
    with urllib.request.urlopen(req, timeout=60) as response:
        return json.load(response)


def main():
    endpoint = os.environ['MAINPATH_DEPLOY_ENDPOINT'].rstrip('/')
    environment = os.environ['MAINPATH_DEPLOY_ENVIRONMENT']
    commit = os.environ['MAINPATH_DEPLOY_COMMIT']
    if urllib.parse.urlparse(endpoint).scheme != 'https' or environment not in ('dev', 'prod') or not re.fullmatch('[a-f0-9]{40}', commit):
        raise SystemExit('Invalid managed deployment target or commit')
    oidc_url = os.environ['ACTIONS_ID_TOKEN_REQUEST_URL']
    oidc_url += ('&' if '?' in oidc_url else '?') + urllib.parse.urlencode({'audience': endpoint})
    token = request(oidc_url, os.environ['ACTIONS_ID_TOKEN_REQUEST_TOKEN'])['value']
    body = {'environment': environment, 'commit': commit}
    component = os.environ.get('MAINPATH_DEPLOY_REPOSITORY')
    if component:
        body['repositoryName'] = component
    accepted = request(endpoint, token, body)
    deployment_id = accepted['deploymentId']
    deadline = time.monotonic() + 30 * 60
    previous = None
    while time.monotonic() < deadline:
        result = request(endpoint + '/' + urllib.parse.quote(deployment_id, safe=''), token)
        state = result['status']
        if state != previous:
            print('Managed deployment:', state, flush=True)
            previous = state
        if state == 'success':
            return
        if state == 'failed':
            failure = result.get('failure', {})
            raise SystemExit('Deployment failed in ' + str(failure.get('stage', 'unknown')) + ': ' + str(failure.get('summary', 'See MainPath deployment status')))
        time.sleep(3)
    raise SystemExit('Timed out waiting for managed deployment')


if __name__ == '__main__':
    main()
