"""Le os APKs (e os da subpasta opcional/) de monitor-frota/app/apps/ e atualiza a lista "apps" do latest.json.
Os celulares com Monitor (Device Owner) instalam/atualizam esses apps sozinhos."""
import json, os, re, subprocess, urllib.parse

APPS_DIR = "monitor-frota/app/apps"
BASE = "https://raw.githubusercontent.com/zael20/painel-mes-tfleet-bdv/main/" + APPS_DIR + "/"
MANIFESTS = ["monitor-frota/app/latest.json", "docs/app/latest.json"]

apps = {}
files = [(f, False) for f in sorted(os.listdir(APPS_DIR))]
OPT = os.path.join(APPS_DIR, "opcional")
if os.path.isdir(OPT):
    files += [("opcional/" + f, True) for f in sorted(os.listdir(OPT))]
for f, optional in files:
    if not f.lower().endswith(".apk"):
        continue
    out = subprocess.run(["aapt", "dump", "badging", os.path.join(APPS_DIR, f)],
                         capture_output=True, text=True).stdout
    m = re.search(r"package: name='([^']+)' versionCode='(\d+)'(?: versionName='([^']*)')?", out)
    if not m:
        print("IGNORADO (nao li o APK):", f)
        continue
    pkg, vc, vn = m.group(1), int(m.group(2)), m.group(3) or ""
    if pkg == "com.frota.monitor":
        print("IGNORADO (o proprio Monitor vai em app/monitor-frota.apk):", f)
        continue
    label = re.search(r"application-label:'([^']*)'", out)
    entry = {"pkg": pkg, "name": label.group(1) if label else f, "versionCode": vc,
             "versionName": vn, "url": BASE + urllib.parse.quote(f)}
    if optional:
        entry["optional"] = True   # so instala onde o app NAO existe; onde ja tem, deixa como esta
    if pkg not in apps or vc > apps[pkg]["versionCode"]:
        apps[pkg] = entry
    print("OK", pkg, vn, vc, f)

lst = sorted(apps.values(), key=lambda a: a["name"].lower())
for p in MANIFESTS:
    if not os.path.exists(p):
        continue
    d = json.load(open(p, encoding="utf-8"))
    d["apps"] = lst
    with open(p, "w", encoding="utf-8") as fh:
        json.dump(d, fh, indent=2, ensure_ascii=False)
        fh.write("\n")
