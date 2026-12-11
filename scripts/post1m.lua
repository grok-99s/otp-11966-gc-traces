local f = io.open("/workspace/bench-otp-11966/srv/body1m.bin", "rb")
wrk.method = "POST"
wrk.body = f:read("*all")
f:close()
wrk.headers["Content-Type"] = "application/octet-stream"
