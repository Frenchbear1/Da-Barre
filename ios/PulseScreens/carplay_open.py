"""CI only: finds the app's icon on the simulator's CarPlay screen and clicks it."""
import subprocess, sys, time
import cv2, numpy as np
icon = cv2.imread(sys.argv[1]); shots = sys.argv[2] + "/" + sys.argv[3]
def grab(name):
    p = f"{shots}-{name}.png"; subprocess.run(["screencapture", "-x", p]); return cv2.imread(p)
def find(img):
    best = (0, 0, 0, 0)
    for s in range(22, 100, 3):
        t = cv2.resize(icon, (s, s), interpolation=cv2.INTER_AREA); m = s // 6
        t = t[m:s - m, m:s - m]                     # leave the rounded corners out
        r = cv2.matchTemplate(img, t, cv2.TM_CCOEFF_NORMED); _, v, _, p = cv2.minMaxLoc(r)
        if v > best[0]: best = (v, p[0] + t.shape[1] // 2, p[1] + t.shape[0] // 2, s)
    return best
def points(img):   # screen pixels -> points
    w = int(subprocess.check_output(["osascript", "-e", 'tell application "Finder" to get item 3 of (get bounds of window of desktop)']).split()[0])
    return w / img.shape[1]
for page in range(4):
    img = grab(f"open-{page}"); v, x, y, s = find(img); print(f"page {page}: match {v:.2f} at {x},{y} size {s}", flush=True)
    if v > 0.7:
        k = points(img); subprocess.run(["cliclick", f"c:{int(x*k)},{int(y*k)}"]); time.sleep(3)
        for _ in range(3):   # a tap can get lost on a busy machine
            v2, x2, y2, s2 = find(grab("opened"))
            if v2 < 0.9 or abs(x2 - x) + abs(y2 - y) > 6: break
            print("tapping again", flush=True); subprocess.run(["cliclick", f"m:{int(x*k)},{int(y*k)}", "w:200", f"dd:{int(x*k)},{int(y*k)}", "w:120", f"du:{int(x*k)},{int(y*k)}"]); time.sleep(5)
        sys.exit(0)
    b = subprocess.run(["osascript", "-e", 'tell application "System Events" to tell process "Simulator" to get {position, size} of (first window whose name contains "CarPlay")'], capture_output=True, text=True)
    print(b.stdout, b.stderr, flush=True)
    try: X, Y, W, H = [int(n) for n in b.stdout.replace(" ", "").split(",")]
    except ValueError: break
    a, c, m = int(X + W * .85), int(X + W * .3), int(Y + H * .55)
    subprocess.run(["cliclick", "-e", "300", f"dd:{a},{m}", f"dm:{(a+c)//2},{m}", f"du:{c},{m}"]); time.sleep(2)
print("app icon not found")
