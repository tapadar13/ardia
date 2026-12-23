import http.server, sys, time
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"
    def log_message(self, *a): pass
    def do_GET(self):
        if self.path.startswith("/slow"):
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", 'attachment; filename="sample.bin"')
            self.send_header("Content-Length", str(200_000_000)); self.end_headers()
            try:
                while True: self.wfile.write(b"\0" * 65536); time.sleep(0.05)
            except OSError: return
        body = b"<title>Download</title><h1>Sample page</h1><script>setTimeout(()=>{location='/slow'},13000)</script>"
        self.send_response(200); self.send_header("Content-Type", "text/html"); self.end_headers(); self.wfile.write(body)
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "w").write(str(s.server_port)); s.serve_forever()
