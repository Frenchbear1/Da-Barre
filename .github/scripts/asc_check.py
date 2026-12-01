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
for path in ["/v1/apps?limit=5", "/v1/bundleIds?limit=50", "/v1/certificates?limit=20", "/v1/profiles?limit=20"]:
    req = urllib.request.Request("https://api.appstoreconnect.apple.com" + path, headers={"Authorization": "Bearer " + tok})
    try:
        d = json.load(urllib.request.urlopen(req))
        print("OK", path, [x["attributes"].get("identifier") or x["attributes"].get("bundleId") or x["attributes"].get("certificateType") or x["attributes"].get("name") for x in d["data"]])
    except urllib.error.HTTPError as e:
        print("FAIL", path, e.code, e.read().decode()[:400])
