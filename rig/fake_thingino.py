#!/usr/bin/env python3
"""Fake Thingino web API for CamFetti tests. Mirrors the real endpoints the app uses:
POST /x/login.cgi, GET|POST /x/api-key.cgi, GET /x/json-config-rtsp.cgi,
POST /x/json-imp.cgi, GET /x/json-motor.cgi, GET /x/ch0.jpg, /x/ch1.jpg,
GET|POST /x/tool-record.cgi, GET|POST /x/tool-sdcard.cgi (POST formats, like the firmware's formatsd),
POST /x/json-prudynt.cgi (mp4 status/start/stop),
GET /x/tool-file-manager.cgi (cd= lists, play= sends the whole file, ignoring Range like the real camera).
Root password: root. RTSP: thingino/thingino on :8554 (MediaMTX).
Rig only: GET /_sdcard sets the card (see sdcard_control), GET /_state reports it."""
import base64, http.server, json, os, secrets, subprocess, sys, threading, time, urllib.parse

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8080
STATE = {"sessions": set(), "api_key": None, "daynight": "day", "x": 1200, "y": 300, "log": [],
         "recorder": {"autostart": False, "channel": 0, "check_interval": 60, "cleanup_enabled": False,
                      "device_path": "%hostname", "duration": 60, "filename": "%Y/%m/%d/%H-%M-%S", "limit": 15,
                      "min_free_mb": 500, "mount": ""},
         "recording": False, "card_bytes": 31_914_983_424,
         # df -h size of the one partition, or None when the camera can't mount anything on the card.
         "partition": "29.7G", "erased": False, "format_seconds": 3, "format_fail": None, "formats": 0}
MOUNT = "/mnt/mmcblk0p1"
FORMAT_LOCK = threading.Lock()

def mounts():
    """Like tool-record.cgi's list_mounts (fat/exfat lines in /etc/mtab): nothing when the card isn't mounted."""
    return [MOUNT] if STATE["card_bytes"] > 0 and STATE["partition"] else []

def human(n):
    """busybox df -h style: 117.2M, 58.2G."""
    for unit, scale in (("T", 2**40), ("G", 2**30), ("M", 2**20), ("K", 2**10)):
        if n >= scale:
            return "%.1f%s" % (n / scale, unit)
    return str(n)

def b64(s):
    return base64.b64encode(s.encode()).decode()

def sdcard_state(last_output=""):
    """The firmware's build_state_payload (www/x/tool-sdcard.cgi), with the fields the app and web page read."""
    present = STATE["card_bytes"] > 0
    df = "Filesystem                Size      Used Available Use% Mounted on\n"
    mtab = ""
    if present and STATE["partition"]:
        df += "/dev/mmcblk0p1  %10s  %8s  %8s   1%% %s" % (STATE["partition"], "1.0M", STATE["partition"], MOUNT)
        mtab = "/dev/mmcblk0p1 %s exfat rw,sync,noatime 0 0" % MOUNT
    return {"has_sdcard": present,
            "device": {"name": "mmcblk0", "node": "/dev/mmcblk0", "size_bytes": STATE["card_bytes"]} if present else None,
            "reports": {"partitions_b64": b64(df), "mounts_b64": b64(mtab)},
            "format": {"last_output_b64": b64(last_output)},
            "filesystems": [{"id": "exfat", "label": "ExFAT", "recommended": True}, {"id": "fat32", "label": "FAT32"}],
            "messages": {"format_warning": "Formatting erases every file on the SD card.",
                         "not_present": "Insert or reseat the SD card to manage it here."}}

def sdcard_error(code, message, status):
    """The firmware's json_error: the message travels base64 encoded."""
    return status, {"error": {"code": code, "message_b64": b64(message)}}

def format_sdcard(form):
    """The firmware's handle_post + format_sdcard + formatsd: one partition spanning the card, synchronous."""
    action = form.get("action", "") or "format"
    if action != "format":
        return sdcard_error(400, "Unsupported action '%s'." % action, 400)
    if STATE["card_bytes"] <= 0:
        return sdcard_error(404, "No SD card detected.", 404)
    fs = (form.get("fstype", "") or "exfat").lower()
    if fs not in ("exfat", "fat32"):
        return sdcard_error(422, "Filesystem '%s' is not supported." % fs, 422)
    # formatsd is a singleton: a second run while one is going exits 1.
    if not FORMAT_LOCK.acquire(blocking=False):
        return sdcard_error(500, "Formatting failed: formatsd is already running. Exiting", 500)
    try:
        STATE["formats"] += 1
        time.sleep(STATE["format_seconds"])
        if STATE["format_fail"]:
            return sdcard_error(500, "Formatting failed: %s" % STATE["format_fail"], 500)
        # fdisk "o n p 1 <default> <default>": partition 1 from sector 2048 to the end of the card.
        STATE["partition"] = human(STATE["card_bytes"] - 2048 * 512)
        STATE["erased"] = True
        out = "- Unmount partition\n- Repartition card\n- Reinsert card\n- Format partition\n- Mount partition\n"
        return 200, {"ok": True, "message": "SD card formatted successfully.", "data": sdcard_state(out)}
    finally:
        FORMAT_LOCK.release()

def sdcard_control(q):
    """GET /_sdcard?state=full|partial|unformatted|none&fail=<text>&seconds=<n>. partial is the real Wyze v3:
    a 62.53 GB card with one 117.2 MB partition. fail makes the next formats fail like formatsd does."""
    state = q.get("state")
    if state == "full":
        STATE.update({"card_bytes": 31_914_983_424, "partition": "29.7G", "erased": False})
    elif state == "partial":
        STATE.update({"card_bytes": 62_534_975_488, "partition": "117.2M", "erased": False})
    elif state == "unformatted":
        STATE.update({"card_bytes": 62_534_975_488, "partition": None, "erased": False})
    elif state == "none":
        STATE.update({"card_bytes": 0, "partition": None})
    if "fail" in q:
        STATE["format_fail"] = q["fail"] or None
    if "seconds" in q:
        STATE["format_seconds"] = float(q["seconds"])
    return {k: STATE[k] for k in ("card_bytes", "partition", "format_fail", "format_seconds", "formats")}
# Days ago -> clip start times. Today is a nonstop stretch with two busy minutes, which come out larger.
CLIP_TIMES = {0: ["08-%02d-00" % m for m in range(10, 30)] + ["12-30-00"], 1: ["21-05-00"]}
BUSY_CLIPS = {"08-15-00", "08-22-00"}

def clip_file():
    out = os.path.join(HERE, ".clip.mp4")
    if not os.path.exists(out):
        subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc=duration=5:size=640x360:rate=15",
                        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-movflags", "+faststart", out], timeout=30)
    return out

def card_tree():
    """Folder path -> [(name, is_dir, size)] for <mount>/cam-rig/YYYY/MM/DD/HH-MM-SS.mp4."""
    import datetime
    root = MOUNT + "/cam-rig"
    if STATE["erased"]:
        return {MOUNT: []}
    clip_file()
    tree = {MOUNT: [("cam-rig", True, 0), ("thingino-firmware.bin", False, 4096)]}
    for ago, times in CLIP_TIMES.items():
        d = datetime.date.today() - datetime.timedelta(days=ago)
        parts = ["%04d" % d.year, "%02d" % d.month, "%02d" % d.day]
        path = root
        for p in parts:
            tree.setdefault(path, [])
            if (p, True, 0) not in tree[path]:
                tree[path].append((p, True, 0))
            path += "/" + p
        tree.setdefault(path, []).extend((t + ".mp4", False, 3_600_000 if t in BUSY_CLIPS else 2_700_000) for t in times)
    return tree
HERE = os.path.dirname(os.path.abspath(__file__))

def snapshot(path):
    out = os.path.join(HERE, ".snap-%s.jpg" % path)
    subprocess.run(["ffmpeg", "-loglevel", "error", "-y", "-rtsp_transport", "tcp", "-i",
                    "rtsp://thingino:thingino@127.0.0.1:8554/%s" % path, "-frames:v", "1", out], timeout=8)
    with open(out, "rb") as f:
        return f.read()

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *a):
        STATE["log"].append(self.command + " " + self.path)
        sys.stderr.write("fake-thingino %s %s\n" % (self.command, self.path))

    def send(self, code, body, ctype="application/json", headers=()):
        data = body if isinstance(body, bytes) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        for k, v in headers:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def session_ok(self):
        c = self.headers.get("Cookie", "")
        return any(("session=%s" % s) in c for s in STATE["sessions"])

    def authed(self):
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        # Like a real Wyze v3 on Thingino: the X-API-Key header alone gets a 401, only token= works.
        key = (q.get("token") or [None])[0]
        return self.session_ok() or (key is not None and key == STATE["api_key"])

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n).decode() if n else ""

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        q = {k: v[0] for k, v in urllib.parse.parse_qs(u.query).items()}
        if u.path == "/":
            return self.send(200, b"<html><head><title>thingino</title></head></html>", "text/html")
        if u.path == "/_login":
            # Rig only: ?delay=4 answers sign-ins slowly, ?drop=1 hangs up on them. No query resets.
            STATE["login_delay"], STATE["login_drop"] = float(q.get("delay", 0)), q.get("drop") == "1"
            return self.send(200, {"ok": True})
        if u.path == "/_sdcard":
            return self.send(200, sdcard_control({k: v[0] for k, v in urllib.parse.parse_qs(u.query, keep_blank_values=True).items()}))
        if u.path == "/x/api-key.cgi":
            if not self.session_ok():
                return self.send(401, {"error": "Session authentication required"})
            if STATE["api_key"]:
                return self.send(200, {"api_key": STATE["api_key"], "exists": True})
            return self.send(200, {"exists": False})
        if not self.authed():
            return self.send(401, {"error": "Authentication required. Use session cookie or X-API-Key header"})
        if u.path == "/x/json-config-rtsp.cgi":
            return self.send(200, {"username": "thingino", "password": "thingino", "onvif_port": "80",
                                   "rtsp_port": "8554", "rtsp_ch0": "ch0", "rtsp_ch1": "ch1", "rtsp_mic": "mic"})
        if u.path == "/x/json-motor.cgi":
            d = q.get("d", "j")
            if d in ("g", "h", "x"):
                STATE["x"] = max(0, min(2560, STATE["x"] + int(q.get("x", "0")) if d != "h" else int(q.get("x", "0"))))
                STATE["y"] = max(0, min(720, STATE["y"] + int(q.get("y", "0")) if d != "h" else int(q.get("y", "0"))))
            return self.send(200, {"code": 200, "result": "success",
                                   "message": {"status": "0", "xpos": STATE["x"], "ypos": STATE["y"]}})
        if u.path in ("/x/ch0.jpg", "/x/ch1.jpg", "/image.jpg"):
            return self.send(200, snapshot("ch1" if "ch1" in u.path else "ch0"), "image/jpeg")
        if u.path == "/_state":
            return self.send(200, {"daynight": STATE["daynight"], "x": STATE["x"], "y": STATE["y"], "log": STATE["log"][-50:],
                                   "recorder": STATE["recorder"], "recording": STATE["recording"],
                                   "partition": STATE["partition"], "formats": STATE["formats"]})
        if u.path == "/_lose_settings":
            # What a real Wyze did overnight: the saved settings go blank while it keeps recording.
            STATE["recorder"].update({"autostart": False, "cleanup_enabled": False, "mount": ""})
            return self.send(200, {"ok": True})
        if u.path == "/x/tool-record.cgi":
            return self.send(200, {"ok": True, "data": {"video": STATE["recorder"], "mounts": mounts()}})
        if u.path == "/x/tool-file-manager.cgi":
            if "play" in q:
                return self.play(q["play"])
            folder = q.get("cd", "/").rstrip("/") or "/"
            tree = card_tree() if STATE["recorder"]["mount"] else {}
            if folder not in tree:
                return self.send(404, {"error": {"code": 404, "message": "Directory not found"}})
            entries = [{"name": n, "path": folder + "/" + n, "size": "-" if d else str(sz), "is_dir": d,
                        "time": "Nov 9 14:05", "perm": "drwxrwxrwx" if d else "-rwxrwxrwx"} for n, d, sz in tree[folder]]
            return self.send(200, {"directory": folder, "parent": os.path.dirname(folder), "breadcrumbs": [], "entries": entries})
        if u.path == "/x/tool-sdcard.cgi":
            return self.send(200, {"ok": True, "data": sdcard_state()})
        return self.send(404, {"error": "not found"})

    def play(self, path):
        # Any .mp4 in the recordings folder plays.
        if not path.startswith(MOUNT + "/cam-rig/") or STATE["erased"] or not path.endswith(".mp4"):
            return self.send(404, b"File not found", "text/plain")
        with open(clip_file(), "rb") as f:
            data = f.read()
        # Like the real camera: busybox httpd doesn't hand Range to the CGI, so the whole file comes back as 200
        # while the headers still say Accept-Ranges (Wyze v3, 2026-11-09).
        return self.send(200, data, "video/mp4", headers=[("Accept-Ranges", "bytes")])

    def do_POST(self):
        u = urllib.parse.urlparse(self.path)
        raw = self.body()
        if u.path == "/x/login.cgi":
            time.sleep(STATE.get("login_delay", 0))
            if STATE.get("login_drop"):
                self.close_connection = True
                return
            try:
                d = json.loads(raw or "{}")
            except ValueError:
                return self.send(400, {"error": {"code": 400, "message": "bad json"}})
            pw = d.get("password", "")
            if d.get("encoding") == "base64":
                pw = base64.b64decode(pw).decode()
            if d.get("username") == "root" and pw == "root":
                sid = secrets.token_hex(16)
                STATE["sessions"].add(sid)
                return self.send(200, {"success": True, "is_default_password": True},
                                 headers=[("Set-Cookie", "session=%s; Path=/; HttpOnly; SameSite=Strict" % sid)])
            return self.send(401, {"error": {"code": 401, "message": "Invalid credentials"}})
        if u.path == "/x/api-key.cgi":
            if not self.session_ok():
                return self.send(401, {"error": "Session authentication required"})
            STATE["api_key"] = secrets.token_hex(32)
            return self.send(200, {"api_key": STATE["api_key"], "generated": True})
        if not self.authed():
            return self.send(401, {"error": "Authentication required. Use session cookie or X-API-Key header"})
        if u.path == "/x/json-imp.cgi":
            d = json.loads(raw or "{}")
            cmd, val = d.get("cmd"), d.get("val")
            if not cmd or val is None:
                return self.send(400, b"missing required parameter cmd", "text/plain")
            if cmd == "daynight":
                STATE["daynight"] = val
            elif cmd == "auto":
                STATE["daynight"] = "auto"
            return self.send(200, {"code": 200, "result": "success", "message": {"cmd": cmd, "val": val}})
        if u.path == "/x/tool-record.cgi":
            # Like the real CGI: every field comes from the form, an empty mount is rejected.
            f = {k: v[0] for k, v in urllib.parse.parse_qs(raw, keep_blank_values=True).items()}
            if f.get("form") != "video":
                return self.send(400, {"error": {"code": 400, "message": "Unsupported form submission"}})
            if not f.get("vr_mount"):
                return self.send(422, {"error": {"code": 422, "message": "Record mount cannot be empty."}})
            r = STATE["recorder"]
            r.update({"autostart": f.get("vr_autostart") == "true", "cleanup_enabled": f.get("vr_cleanup_enabled") == "true",
                      "channel": int(f.get("vr_channel", "0")), "device_path": f.get("vr_device_path", ""),
                      "duration": int(f.get("vr_duration", "60")), "filename": f.get("vr_filename", ""),
                      "limit": int(f.get("vr_limit", "15")), "min_free_mb": int(f.get("vr_min_free_mb", "500")),
                      "check_interval": int(f.get("vr_check_interval", "60")), "mount": f["vr_mount"]})
            return self.send(200, {"ok": True, "message": "Video recorder settings updated.",
                                   "data": {"video": r, "mounts": mounts()}})
        if u.path == "/x/tool-sdcard.cgi":
            f = {k: v[0] for k, v in urllib.parse.parse_qs(raw, keep_blank_values=True).items()}
            code, body = format_sdcard(f)
            return self.send(code, body)
        if u.path == "/x/json-prudynt.cgi":
            mp4 = json.loads(raw or "{}").get("mp4", {})
            if "status" in mp4:
                return self.send(200, {"mp4": {"status": {"ch0": STATE["recording"], "ch1": False}}})
            if "start" in mp4:
                if not STATE["recorder"]["mount"]:
                    return self.send(200, {"mp4": {"start": "mount path is empty"}})
                STATE["recording"] = True
                return self.send(200, {"mp4": {"start": "ok"}})
            if "stop" in mp4:
                STATE["recording"] = False
                return self.send(200, {"mp4": {"stop": "ok"}})
            return self.send(200, {})
        return self.send(404, {"error": "not found"})

http.server.ThreadingHTTPServer(("0.0.0.0", PORT), H).serve_forever()
