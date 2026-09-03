import http.server, socketserver, functools, os

DIR = "/Users/macbook/Documents/GitHub/iOS/PDFEditor/onboarding-preview"
os.chdir(DIR)
Handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=DIR)
socketserver.TCPServer.allow_reuse_address = True
with socketserver.TCPServer(("127.0.0.1", 8137), Handler) as httpd:
    print("serving", DIR, "on 8137")
    httpd.serve_forever()
