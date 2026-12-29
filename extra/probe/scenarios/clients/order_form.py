"""Serves a form a click anywhere sends, and counts how often it comes: tells
the count as the form's page is asked for again."""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

FORM = (
    '<title>Form</title><body style="margin:0;height:100vh;background:#cde" '
    'onclick="document.forms[0].submit()">'
    '<form method="post" action="/order"><input name="item" value="42"></form>'
)
forms = 0
orders = 0


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        global forms
        if self.path != '/form':
            return self.answer('<title>Order</title>No order')
        forms += 1
        if forms > 1:
            print(f'form-again-after-{orders}-order', flush=True)
        self.answer(FORM)

    def do_POST(self):
        global orders
        orders += 1
        self.rfile.read(int(self.headers.get('Content-Length') or 0))
        self.answer('<title>Order</title>Ordered')

    def answer(self, page):
        body = page.encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


ThreadingHTTPServer(('127.0.0.1', 18733), Handler).serve_forever()
