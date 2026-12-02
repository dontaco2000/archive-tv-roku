#!/usr/bin/env python3
"""Zip the Archive TV channel for sideloading onto a Roku.

  python tools/package.py                          -> ArchiveTV-Roku.zip (upload it on the Roku's developer page)
  python tools/package.py --qr-ip 192.168.1.50     -> also bakes a QR code for the phone remote at that Roku address
                                                      (needs: pip install segno)
  python tools/package.py --install 192.168.1.50 --password YOURPASSWORD
                                                   -> zips and uploads it to the Roku for you (needs curl)
"""
import argparse, os, re, shutil, subprocess, sys, tempfile, zipfile

ap = argparse.ArgumentParser()
ap.add_argument('--qr-ip', help="the Roku's address: bakes a QR code for the phone remote (the app shows the address as text without it)")
ap.add_argument('--install', metavar='ROKU_IP', help='upload the zip to this Roku (developer mode must be on)')
ap.add_argument('--password', help="the Roku's developer-mode password (used with --install)")
ap.add_argument('-o', '--out', default='ArchiveTV-Roku.zip')
a = ap.parse_args()

root = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'channel')
tmp = tempfile.mkdtemp()
try:
    src = os.path.join(tmp, 'channel')
    shutil.copytree(root, src)
    ip = a.qr_ip or ''
    if ip:
        import segno
        segno.make('http://%s:8765' % ip, error='m').save(os.path.join(src, 'images', 'qr.png'), scale=9, border=4, dark='#000000', light='#FFFFFF')
    with open(os.path.join(src, 'data', 'qr_ip.txt'), 'w', newline='\n') as f:
        f.write(ip)
    with zipfile.ZipFile(a.out, 'w', zipfile.ZIP_DEFLATED) as z:
        for d, _, files in os.walk(src):
            for name in files:
                p = os.path.join(d, name)
                z.write(p, os.path.relpath(p, src).replace('\\', '/'))
    print('built', os.path.abspath(a.out), os.path.getsize(a.out), 'bytes')
finally:
    shutil.rmtree(tmp, ignore_errors=True)

if a.install:
    if not a.password:
        sys.exit('--install needs --password')
    r = subprocess.run(['curl', '-s', '--digest', '-u', 'rokudev:' + a.password, '-F', 'mysubmit=Install',
                        '-F', 'archive=@' + a.out, 'http://%s/plugin_install' % a.install], capture_output=True, text=True)
    print(re.sub(r'<[^>]+>', ' ', r.stdout)[-400:])
