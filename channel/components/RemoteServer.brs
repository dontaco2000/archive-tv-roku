' Phone remote: a tiny web server on port 8765 (home Wi-Fi only, no password). The phone page sends commands as
' "kind|value" strings in the cmd field; MainScene runs them and keeps the info field (JSON) up to date.

sub init()
    m.top.functionName = "run"
end sub

sub run()
    port = CreateObject("roMessagePort")
    srv = CreateObject("roStreamSocket")
    addr = CreateObject("roSocketAddress")
    addr.setPort(8765)
    srv.setAddress(addr)
    srv.setReuseAddr(true)
    if not srv.listen(4) then
        m.top.status = "listen failed"
        print "remote: listen failed"
        return
    end if
    srv.setMessagePort(port)
    srv.notifyReadable(true)
    m.top.status = "listening"
    print "remote: listening on 8765"
    while true
        msg = wait(0, port)
        if type(msg) = "roSocketEvent" then
            if srv.isReadable() then
                c = srv.accept()
                if c <> invalid then serve(c)
            end if
        end if
    end while
end sub

sub serve(c as object)
    n = 0
    for t = 1 to 20
        n = c.getCountRcvBuf()
        if n > 0 then exit for
        sleep(50)
    end for
    if n = 0 then
        c.close()
        return
    end if
    buf = CreateObject("roByteArray")
    buf[n - 1] = 0
    c.receive(buf, 0, n)
    req = buf.toAsciiString()
    line = req.split(chr(10))[0].trim()
    parts = line.split(" ")
    path = "/"
    if parts.count() >= 2 then path = parts[1]
    route = path
    q = Instr(1, path, "?")
    if q > 0 then route = Left(path, q - 1)
    ctype = "text/plain"
    body = "ok"
    bytes = invalid
    if route = "/" then
        ctype = "text/html"
        body = ReadAsciiFile("pkg:/data/remote.html")
    else if route = "/key" then
        m.top.cmd = "key|" + param(path, "k")
    else if route = "/channel" then
        m.top.cmd = "channel|" + param(path, "n")
    else if route = "/zip" then
        m.top.cmd = "zip|" + param(path, "z")
    else if route = "/search" then
        m.top.cmd = "search|" + param(path, "q")
    else if route = "/power" then
        m.top.cmd = "power|"
    else if route = "/state" then
        ctype = "application/json"
        body = m.top.info
    else if Left(route, 6) = "/logo/" then
        n = Mid(route, 7).toInt()
        bytes = CreateObject("roByteArray")
        if n > 0 and bytes.readFile("pkg:/images/logos/" + n.toStr() + ".png") then
            ctype = "image/png"
        else
            bytes = invalid
            body = "not found"
        end if
    else
        body = "not found"
    end if
    hdr = "HTTP/1.1 200 OK" + chr(13) + chr(10) + "Content-Type: " + ctype + chr(13) + chr(10) + "Cache-Control: no-store" + chr(13) + chr(10) + "Connection: close" + chr(13) + chr(10) + chr(13) + chr(10)
    out = CreateObject("roByteArray")
    if bytes <> invalid then
        out.fromAsciiString(hdr)
        out.append(bytes)
    else
        out.fromAsciiString(hdr + body)
    end if
    send(c, out)
    c.close()
end sub

function param(path as string, name as string) as string
    i = Instr(1, path, name + "=")
    if i = 0 then return ""
    v = Mid(path, i + Len(name) + 1)
    j = Instr(1, v, "&")
    if j > 0 then v = Left(v, j - 1)
    v = v.replace("+", " ")
    return CreateObject("roUrlTransfer").Unescape(v)
end function

sub send(c as object, ba as object)
    total = ba.count()
    sent = 0
    tries = 0
    while sent < total and tries < 200
        r = c.send(ba, sent, total - sent)
        if r > 0 then
            sent = sent + r
        else
            tries = tries + 1
            sleep(20)
        end if
    end while
end sub
