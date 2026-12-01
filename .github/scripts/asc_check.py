# Checks the App Store Connect key: signs a JWT with openssl and calls GET /v1/apps. Prints status only.
import base64, json, subprocess, sys, time, urllib.request
kid, iss, path = sys.argv[1:4]
b = lambda d: base64.urlsafe_b64encode(d).rstrip(b"=")
h = b(json.dumps({"alg": "ES256", "kid": kid, "typ": "JWT"}).encode())
p = b(json.dumps({"iss": iss, "iat": int(time.time()), "exp": int(time.time()) + 600, "aud": "appstoreconnect-v1"}).encode())
der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", path], input=h + b"." + p, capture_output=True, check=True).stdout
# DER ECDSA signature -> raw r||s
i = 2 if der[1] < 0x80 else 3
def rd(i):
    n = der[i + 1]; v = der[i + 2:i + 2 + n]; return v.lstrip(b"\0").rjust(32, b"\0"), i + 2 + n
r, i = rd(i); s, _ = rd(i)
tok = (h + b"." + p + b"." + b(r + s)).decode()
req = urllib.request.Request("https://api.appstoreconnect.apple.com/v1/apps?limit=5", headers={"Authorization": "Bearer " + tok})
try:
    d = json.load(urllib.request.urlopen(req)); print("ASC key works. Apps:", [a["attributes"]["bundleId"] for a in d["data"]])
except urllib.error.HTTPError as e:
    print("ASC key REJECTED:", e.code, e.read().decode()[:300]); sys.exit(1)
