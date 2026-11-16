"""Isolated loopback fixture: status returns its PID; exit closes its listener."""

import os
from pathlib import Path
import socket
import subprocess
import sys
import time

mode, record = sys.argv[1:]


def request(command):
    port = int(Path(record).read_text())
    with socket.create_connection(("127.0.0.1", port), timeout=2) as client:
        client.sendall(command.encode())
        return client.recv(64).decode()


if mode == "serve":
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        listener.settimeout(30)
        pending = Path(record + ".tmp")
        pending.write_text(str(listener.getsockname()[1]))
        pending.replace(record)
        while True:
            with listener.accept()[0] as client:
                command = client.recv(64).decode()
                client.sendall(str(os.getpid()).encode())
                if command == "exit":
                    break
elif mode == "start":
    Path(record).unlink(missing_ok=True)
    process = subprocess.Popen(
        [sys.executable, __file__, "serve", record],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    for _ in range(200):
        if Path(record).exists():
            print(request("check"))
            break
        if process.poll() is not None:
            sys.exit(1)
        time.sleep(0.01)
    else:
        process.terminate()
        process.wait()
        sys.exit(1)
else:
    try:
        print(request(mode))
    except (OSError, ValueError):
        sys.exit(1)
