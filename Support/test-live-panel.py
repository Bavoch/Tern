"""Compile a private copy, hold an actual SOCKS tunnel through a broken and two valid UI edits."""
import os, re, selectors, shutil, socket, subprocess, tempfile, time
from pathlib import Path

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="tern-live-") as directory:
    work = Path(directory)
    for folder in ("macOS", "Bridge", "BridgeKit", "PortCheck", "Guard", "Tests", "scripts"):
        shutil.copytree(root / folder, work / folder)
    shutil.copy(root / "Package.swift", work)
    (work / "mihomo").symlink_to(root / "mihomo")
    app = work / "macOS/App.swift"
    source = app.read_text().replace('storage.appendingPathComponent("lock")', 'root.appendingPathComponent("lock")')
    source = source.replace('    let args = CommandLine.arguments', '''
    Task {
      do {
        var routes = try Routes([Source(name: "test", data: Data(#"[{"type":"http","server":"127.0.0.1","port":9,"name":"A"}]"#.utf8))])
        routes.routing = .global
        let probe = Core(directory: root)
        let port = try await probe.start(routes, selection: "A", purpose: .probe)
        let id = try await probe.identity(port)
        self.model.draft.name = "kept"
        self.model.screen = .settings
        self.startLivePanel()
        FileHandle.standardOutput.write(Data("PROBE \\(port) \\(id.0)\\n".utf8))
        while !Task.isCancelled { try await Task.sleep(for: .seconds(1)) }
      } catch { fatalError(String(describing: error)) }
    }
    return
    let args = CommandLine.arguments''')
    source = source.replace('        host.rootView = factory.make', '        precondition(self.model.draft.name == "kept" && self.model.screen == .settings)\n        host.rootView = factory.make')
    source = source.replace('popup?.performClose(nil) }\n      }','popup?.performClose(nil) }\n        FileHandle.standardOutput.write(Data("WIDTH \\(Int(host.view.fittingSize.width))\\n".utf8))\n      }')
    app.write_text(source)
    child = subprocess.Popen(["scripts/dev.sh"], cwd=work, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    sel = selectors.DefaultSelector()
    sel.register(child.stdout, selectors.EVENT_READ)
    log = ""
    def until(text, timeout=50):
        global log
        deadline = time.monotonic() + timeout
        while text not in log:
            assert sel.select(max(0,deadline-time.monotonic())), (text,log[-2000:])
            chunk = os.read(child.stdout.fileno(),65536).decode(errors="replace")
            assert chunk, log[-3000:]
            log += chunk
            if "WIDTH" in text and "error:" in chunk: raise AssertionError(log[-2200:])
    try:
        until("[pandago] native-source-watch")
        until("PROBE ")
        port,pid = map(int,re.search(r"PROBE (\d+) (\d+)",log).groups())
        panel = work / "macOS/Panel.swift"
        original = panel.read_text()
        with socket.socket() as server, socket.create_connection(("127.0.0.1", port),5) as tunnel:
            server.bind(("127.0.0.1",0))
            server.listen()
            server.settimeout(5)
            tunnel.sendall(b"\x05\x01\x00")
            assert tunnel.recv(2,socket.MSG_WAITALL)==b"\x05\x00"
            tunnel.sendall(b"\x05\x01\x00\x01\x7f\x00\x00\x01"+server.getsockname()[1].to_bytes(2,"big"))
            assert tunnel.recv(10,socket.MSG_WAITALL)[:2]==b"\x05\x00"
            with server.accept()[0] as peer:
                peer.settimeout(3)
                for width in (374,0,382):
                    log = ""
                    tunnel.sendall(b"ping")
                    assert peer.recv(4,socket.MSG_WAITALL)==b"ping"
                    panel.write_text(original.replace("width: CGFloat = 360","width: CGFloat = "+str(width)) if width else original+"\ninvalid swift syntax\n")
                    until("WIDTH "+str(width) if width else "继续使用上次界面",25)
                    peer.sendall(b"pong")
                    assert tunnel.recv(4,socket.MSG_WAITALL)==b"pong"
                    assert str(pid) in subprocess.check_output(["lsof","-t","-nP",f"-iTCP:{port}","-sTCP:LISTEN"],text=True).split()
                    print("host",child.pid,"core",pid,"port",port,"width",width or "rejected",flush=True)
    finally:
        child.terminate()
        child.wait(timeout=8)
        if "port" in globals():
            for _ in range(50):
                if subprocess.run(["lsof","-nP",f"-iTCP:{port}","-sTCP:LISTEN"],stdout=subprocess.DEVNULL).returncode==1:break
                time.sleep(.1)
            else:raise AssertionError("probe still listening")
