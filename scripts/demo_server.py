#!/usr/bin/env python3
"""Local manual QA site. Serves a synthetic, NON-INSTALLABLE IPA-shaped fixture."""
import argparse, io, plistlib, socket, zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit, quote

SIGNATURE='token=A%2BB%2FC&v=1'

def make_fixture():
    output=io.BytesIO()
    with zipfile.ZipFile(output,'w',zipfile.ZIP_DEFLATED) as z:
        z.writestr('Payload/VelaFixture.app/Info.plist',plistlib.dumps({
            'CFBundleIdentifier':'test.vela.fixture','CFBundleName':'结构测试文件-不可安装',
            'CFBundleDisplayName':'结构测试文件-不可安装','CFBundleExecutable':'Fixture','CFBundleVersion':'1',
            'CFBundleShortVersionString':'0.0'}))
        z.writestr('Payload/VelaFixture.app/Fixture',b'NOT AN EXECUTABLE. Synthetic test fixture only.')
    return output.getvalue()

IPA=make_fixture()

class Handler(BaseHTTPRequestHandler):
    def send(self,body,status=200,kind='text/html; charset=utf-8',headers=None):
        if isinstance(body,str):body=body.encode()
        self.send_response(status)
        self.send_header('Content-Type',kind)
        self.send_header('Content-Length',str(len(body)))
        self.send_header('Cache-Control','no-store')
        for key,value in (headers or {}).items():self.send_header(key,value)
        self.end_headers();self.wfile.write(body)
    def do_GET(self):
        parsed=urlsplit(self.path)
        base='http://'+self.headers.get('Host','localhost:8765')
        install='itms-services://?action=download-manifest&url='+quote(base+'/manifest.plist',safe='')
        if parsed.path in ['/','/dynamic']:
            links='' if parsed.path=='/dynamic' else f'<p><a href="{install}">清单安装入口</a></p><p><a href="/direct.ipa?{SIGNATURE}">明文 IPA</a></p>'
            self.send(f'''<!doctype html><html lang="zh"><meta name="viewport" content="width=device-width, initial-scale=1"><meta charset="utf-8">
<style>body{{font:17px system-ui;padding:24px;line-height:1.6}}button,a{{display:block;margin:16px 0}}button{{padding:14px}}</style>
<h1>VelaIPA 本地测试</h1><p>此页面只提供结构测试文件，不能安装或运行。</p>{links}
<button id="dynamic">点击生成安装入口</button>
<p><a href="/noext?{SIGNATURE}">无扩展名下载响应</a></p><p><a href="/fake.ipa">假 IPA（应拒绝）</a></p><p><a href="/expired.ipa">过期地址（应报错）</a></p>
<script>document.getElementById('dynamic').onclick=async()=>{{const r=await fetch('/api');const data=await r.json();location.href=data.installURL;}};</script></html>''',headers={'Set-Cookie':'vela_demo=ready; Path=/; HttpOnly; SameSite=Lax'})
        elif parsed.path=='/api':
            import json
            self.send(json.dumps({'installURL':install}),kind='application/json')
        elif parsed.path=='/manifest.plist':
            data={'items':[{'metadata':{'title':'结构测试文件-不可安装','bundle-version':'0.0','bundle-identifier':'test.vela.fixture','kind':'software'},'assets':[{'kind':'software-package','url':base+'/noext?'+SIGNATURE}]}]}
            self.send(plistlib.dumps(data),kind='application/xml')
        elif parsed.path in ['/noext','/direct.ipa']:
            if 'vela_demo=ready' not in self.headers.get('Cookie',''):
                self.send('Cookie required',403)
            elif parsed.query!=SIGNATURE:
                self.send('Signed query changed',403)
            else:self.send(IPA,kind='application/octet-stream',headers={'Content-Disposition':'attachment; filename="VelaFixture.ipa"'})
        elif parsed.path=='/fake.ipa':self.send('<html>This is not an IPA.</html>')
        elif parsed.path=='/expired.ipa':self.send('Expired',403)
        else:self.send('Not found',404)
    def log_message(self,format,*args):
        # Do not print query strings/cookie values into routine request logs.
        print(self.command,urlsplit(self.path).path,flush=True)

if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--port',type=int,default=8765)
    args=parser.parse_args()
    print(f'Open http://<computer-LAN-IP>:{args.port}/ in VelaIPA on the same network.')
    print('Synthetic fixtures only. This server does not sign or distribute real apps.')
    ThreadingHTTPServer(('0.0.0.0',args.port),Handler).serve_forever()

