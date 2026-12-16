#!/usr/bin/env python3
"""Local WebKit regression fixture; no real accounts or credentials."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import argparse
from html import escape
import socket
from time import sleep

class Handler(BaseHTTPRequestHandler):
    def html(self, content, cookie=None):
        data = ('<!doctype html><meta charset="utf-8"><style>body{font:20px system-ui;padding:32px;background:#f5f5f3;color:#202322}button,a{font:inherit;padding:12px}</style>' + content).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(data)))
        if cookie:
            self.send_header('Set-Cookie', cookie)
        self.end_headers()
        try:
            self.wfile.write(data)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        if self.path == '/login':
            self.html('''<title>Scrim ブラウザ確認</title><h1>Scrim</h1><p>タイトルバーなしのパネルです。</p>
<p>通常時はページを操作でき、編集時はパネルを移動できます。</p>
<button id="login" onclick="window.open('/popup','scrim-login')">別窓でログイン（テスト）</button>
<p><a id="normal" href="/destination?source=panel%2Fweb#detail">資料を開く</a></p>
<p><a id="blank" href="/destination?source=blank#detail" target="_blank">別タブで資料を開く</a></p>
<p><a id="router" href="/destination?source=router" onclick="event.preventDefault(); history.pushState({}, '', this.href)"><span>サイト内の資料を開く</span></a></p>
<p><a id="fragment" href="#login">ページ内のログインボタンへ</a></p>
<p><input placeholder="通常時の入力を確認"></p>
<script>document.cookie='opener=present; SameSite=Lax; path=/';
addEventListener('storage',e=>{if(e.key==='oAuthQuery' && e.newValue)localStorage.setItem('storageCallback','received')});
addEventListener('message',e=>{if(e.origin===location.origin && e.data==='complete')location.href='/signed-in'});</script>''')
        elif self.path.partition('?')[0] == '/destination':
            self.html('<title>Scrim リンク確認</title><h1 id="detail">リンク先の資料</h1>')
        elif self.path == '/popup':
            if 'opener=present' not in self.headers.get('Cookie', ''):
                self.html('<h1>cookie-sharing-failed</h1>')
            else:
                self.html('''<title>ログイン確認</title><h1>テスト用ログイン</h1>
<p><a id="account" href="/account" onclick="event.preventDefault(); document.body.dataset.account='selected'">アカウントを選択</a></p>
<form action="/post" method="post"><input type="hidden" name="token" value="synthetic-only">
<button id="continue">ログインを完了（テスト）</button></form>''')
        elif self.path == '/complete':
            self.html('''<title>完了</title><script>localStorage.setItem('oAuthQuery','synthetic');window.opener.postMessage('complete',location.origin);setTimeout(()=>window.close(),500)</script>''')
        elif self.path == '/signed-in':
            authenticated = 'session=fixture' in self.headers.get('Cookie', '')
            self.html('<title>ログイン済み</title><h1>' + ('signed-in' if authenticated else 'session-missing') + '</h1>')
        elif self.path == '/user-agent':
            self.html('<body>' + escape(self.headers.get('User-Agent', '')) + '</body>')
        elif self.path == '/recovery':
            self.html('''<title>Recovery fixture</title><h1>Recovery fixture</h1>
<form action="/recovery-post" method="post"><button id="submit">Submit fixture form</button></form>''')
        elif self.path == '/loading-slow':
            sleep(1.4)
            self.html('<title>Slow fixture</title><h1>Ready</h1>')
        elif self.path == '/loading-delayed':
            self.html('''<title>Delayed fixture</title><script>
setTimeout(() => { document.body.innerHTML = '<h1 id="ready">Ready</h1>' }, 1400)
</script>''')
        elif self.path == '/loading-painted':
            self.html('''<title>Painted fixture</title><button id="ready">Ready</button>
<img hidden src="/loading-resource">''')
        elif self.path == '/loading-resource':
            sleep(3.0)
            self.send_error(404)
        elif self.path == '/loading-white':
            self.html('<title>White fixture</title><style>html,body{background:white}</style>')
        elif self.path == '/oauth/callback?code=synthetic':
            self.html('<title>Fixture callback</title><h1>Fixture callback</h1>')
        elif self.path == '/recovery-reopen':
            if 'drop_recovery=1' in self.headers.get('Cookie', ''):
                self.connection.shutdown(socket.SHUT_RDWR)
                self.close_connection = True
                return
            self.html('<title>Recovery reconnect</title><h1>Recovery reconnect</h1>',
                      cookie='drop_recovery=1; HttpOnly; SameSite=Lax; path=/recovery-reopen')
        else:
            self.send_error(404)

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get('Content-Length', '0')))
        if self.path == '/recovery-post':
            count = 2 if 'recovery_post=1' in self.headers.get('Cookie', '') else 1
            self.html('<title>Submitted fixture form</title><h1>Submitted fixture form</h1>',
                      cookie=f'recovery_post={count}; SameSite=Lax; path=/')
            return
        if self.path != '/post' or body != b'token=synthetic-only':
            self.send_error(400)
            return
        self.send_response(302)
        self.send_header('Location', '/complete')
        self.send_header('Set-Cookie', 'session=fixture; HttpOnly; SameSite=Lax; path=/')
        self.send_header('Content-Length', '0')
        self.end_headers()

if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--port', type=int, default=18764)
    args = parser.parse_args()
    server = ThreadingHTTPServer(('127.0.0.1', args.port), Handler)
    print(f'http://127.0.0.1:{server.server_port}/login', flush=True)
    server.serve_forever()
