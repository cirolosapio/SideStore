#!/usr/bin/env python3
"""Writes catalogo.json, where our SideStore looks for its updates: catalogo.py <SideStore.ipa> <release tag> "<what's new>"

The version, size and SHA-256 must be those of the IPA in the release, or SideStore refuses the update.
Publish the release first, then push the catalogue to the salotto branch: every iPhone with our build will offer it.
"""
import datetime, hashlib, json, pathlib, plistlib, re, sys, zipfile

ipa, tag, notes = sys.argv[1:]
data = pathlib.Path(ipa).read_bytes()
with zipfile.ZipFile(ipa) as z:
    name = next(n for n in z.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n))
    info = plistlib.loads(z.read(name))

release = {
    "version": info["CFBundleShortVersionString"],
    "date": datetime.datetime.now(datetime.UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "localizedDescription": notes,
    "downloadURL": f"https://github.com/cirolosapio/SideStore/releases/download/{tag}/SideStore.ipa",
    "size": len(data),
    "sha256": hashlib.sha256(data).hexdigest(),
    "minOSVersion": info["MinimumOSVersion"],
}
catalogue = {
    # Version 1: from 2 on, SideStore wants every permission of the app listed here
    "version": 1,
    "name": "SideStore nostra",
    "identifier": info["CFBundleIdentifier"],
    "sourceURL": "https://raw.githubusercontent.com/cirolosapio/SideStore/salotto/prova/catalogo.json",
    "apps": [{
        "name": "SideStore",
        "bundleIdentifier": info["CFBundleIdentifier"],
        "developerName": "SideStore Team, build non ufficiale",
        "localizedDescription": "SideStore con il rinnovo automatico e le nostre correzioni. Non è la versione ufficiale.",
        "iconURL": "https://sidestore.io/apps-v2.json/apps/sidestore/icon.png",
        "tintColor": "A405FA",
        "versions": [release],
    }],
    "news": [],
}
out = pathlib.Path(__file__).with_name("catalogo.json")
out.write_text(json.dumps(catalogue, ensure_ascii=False, indent=2) + "\n")
print(out, release["version"])
