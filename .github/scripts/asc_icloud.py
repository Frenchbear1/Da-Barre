# Makes sure the app's App ID has the iCloud capability (needed for iCloud key-value sync between
# iPhone and iPad). Idempotent. Prints status only. Exit 0 even if it can't (the build then drops the
# iCloud entitlement so TestFlight still works).
import base64, json, subprocess, sys, time, urllib.request
kid, iss, path, bundle = sys.argv[1:5]
b = lambda d: base64.urlsafe_b64encode(d).rstrip(b"=")
h = b(json.dumps({"alg": "ES256", "kid": kid, "typ": "JWT"}).encode())
p = b(json.dumps({"iss": iss, "iat": int(time.time()), "exp": int(time.time()) + 600, "aud": "appstoreconnect-v1"}).encode())
der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", path], input=h + b"." + p, capture_output=True, check=True).stdout
i = 2 if der[1] < 0x80 else 3
def rd(i):
    n = der[i + 1]; v = der[i + 2:i + 2 + n]; return v.lstrip(b"\0").rjust(32, b"\0"), i + 2 + n
r, i = rd(i); s, _ = rd(i)
tok = (h + b"." + p + b"." + b(r + s)).decode()
def call(method, url, body=None):
    req = urllib.request.Request("https://api.appstoreconnect.apple.com" + url, method=method,
                                 data=json.dumps(body).encode() if body else None,
                                 headers={"Authorization": "Bearer " + tok, "Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(req))
try:
    ids = call("GET", f"/v1/bundleIds?filter[identifier]={bundle}&limit=5")["data"]
    bid = next(x["id"] for x in ids if x["attributes"]["identifier"] == bundle)
    caps = call("GET", f"/v1/bundleIds/{bid}/bundleIdCapabilities")["data"]
    if any(c["attributes"]["capabilityType"] == "ICLOUD" for c in caps):
        print("ICLOUD already on"); print("ICLOUD_OK")
    else:
        call("POST", "/v1/bundleIdCapabilities", {"data": {"type": "bundleIdCapabilities", "attributes": {
            "capabilityType": "ICLOUD", "settings": [{"key": "ICLOUD_VERSION", "options": [{"key": "XCODE_6"}]}]},
            "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bid}}}}})
        print("ICLOUD turned on"); print("ICLOUD_OK")
except urllib.error.HTTPError as e:
    print("ICLOUD FAIL", e.code, e.read().decode()[:500])
except Exception as e:
    print("ICLOUD FAIL", e)
# Sign in with Apple (Da Barre accounts). Same idea: turn it on, or the build drops the entitlement.
try:
    ids = call("GET", f"/v1/bundleIds?filter[identifier]={bundle}&limit=5")["data"]
    bid = next(x["id"] for x in ids if x["attributes"]["identifier"] == bundle)
    caps = call("GET", f"/v1/bundleIds/{bid}/bundleIdCapabilities")["data"]
    if any(c["attributes"]["capabilityType"] == "APPLE_ID_AUTH" for c in caps):
        print("APPLE_ID_AUTH already on"); print("SIWA_OK")
    else:
        call("POST", "/v1/bundleIdCapabilities", {"data": {"type": "bundleIdCapabilities", "attributes": {
            "capabilityType": "APPLE_ID_AUTH", "settings": [{"key": "APPLE_ID_AUTH_APP_CONSENT", "options": [{"key": "PRIMARY_APP_CONSENT"}]}]},
            "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bid}}}}})
        print("APPLE_ID_AUTH turned on"); print("SIWA_OK")
except urllib.error.HTTPError as e:
    print("APPLE_ID_AUTH FAIL", e.code, e.read().decode()[:500])
except Exception as e:
    print("APPLE_ID_AUTH FAIL", e)
