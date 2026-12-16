#!/usr/bin/env python3
# BismiLLAH Ar-Rahman Ar-Raheem. 7 Rojab 1448 AH — the BirrStore Catalyst
# shipper: uploads the deployment payload to the dedicated AppSail instance and
# merges the internal-services env into its full configuration (GET → merge →
# PUT, the shape appsail_env_set.py proved). Runs inside the relay workflow.
import json, os, sys, urllib.request, urllib.error

API = 'https://api.catalyst.zoho.com'
PROJECT = os.environ['CATALYST_PROJECT']
APP = os.environ['CATALYST_APP']
AT = os.environ['ZCATALYST_TOKEN']
TGZ = os.environ.get('SHIP_TGZ', '/tmp/ship/app.tgz')

def call(method, path, data=None, headers=None, raw=False):
    h = {'Authorization': 'Bearer ' + AT, 'Accept': 'application/vnd.catalyst.v2+json'}
    if headers: h.update(headers)
    req = urllib.request.Request(API + path, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(req, timeout=300) as r:
            b = r.read().decode()
            return r.status, b if raw else json.loads(b or '{}')
    except urllib.error.HTTPError as e:
        b = e.read().decode()
        try: return e.code, json.loads(b or '{}')
        except Exception: return e.code, b[:400]

# 1. the code deploy (multipart)
boundary = '----BirrStoreShip7Rojab1448'
with open(TGZ, 'rb') as f: payload = f.read()
parts = []
parts.append(('--' + boundary, 'Content-Disposition: form-data; name="file"; filename="app.tgz"\r\nContent-Type: application/gzip\r\n\r\n'.encode() + payload))
body = b'\r\n'.join(p[0].encode() if isinstance(p[0], str) else p[0] for p in []) if False else None
mp = bytearray()
mp += (f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="app.tgz"\r\nContent-Type: application/gzip\r\n\r\n').encode()
mp += payload + b'\r\n'
mp += f'--{boundary}--\r\n'.encode()
s, r = call('POST', f'/baas/v1/project/{PROJECT}/appsail/{APP}/deploy',
            data=bytes(mp), headers={'Content-Type': f'multipart/form-data; boundary={boundary}'}, raw=True)
print('deploy:', s, str(r)[:500])

# 2. the env merge (GET the full config → merge → PUT whole)
s, det = call('GET', f'/baas/v1/project/{PROJECT}/appsail/{APP}')
if s != 200 or not isinstance(det, dict) or det.get('status') != 'success':
    print('config GET:', s, str(det)[:300]); sys.exit(1)
app = det['data']; cfg = app.get('configuration') or {}
env = dict((cfg.get('environment') or {}).get('variables') or {})
env.update({
    'INTERNAL_LIGHTBASE_S3_ENDPOINT': 'https://birrcos2-hostless.hostless.app',
    'INTERNAL_LIGHTBASE_S3_PREFIX': 'lightbase-internal',
    'INTERNAL_LIGHTBASE_ADMIN_PASSWORD': 'Laailaaha-illa-ALLAH',
    'INTERNAL_COS2_ADMIN_PASSWORD': 'Laailaaha-illa-ALLAH',
})
put = {
    'name': app.get('name'),
    'memory': app.get('memory'),
    'configuration': {
        'startup_command': cfg.get('startup_command'),
        'port': cfg.get('port'),
        'disk': cfg.get('disk'),
        'environment': {'variables': env},
    },
}
s2, r2 = call('PUT', f'/baas/v1/project/{PROJECT}/appsail/{APP}', data=json.dumps(put).encode(),
              headers={'Content-Type': 'application/json'}, raw=True)
print('env PUT:', s2, str(r2)[:400])
if s2 in (400, 405) and 'METHOD' in str(r2).upper():
    s2, r2 = call('POST', f'/baas/v1/project/{PROJECT}/appsail/{APP}', data=json.dumps(put).encode(),
                  headers={'Content-Type': 'application/json'}, raw=True)
    print('env POST retry:', s2, str(r2)[:400])
