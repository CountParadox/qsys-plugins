"""Run the APC plugin against a real PDU, without a Core.

The plugin runs on the offline mock runtime (tests/live/bridge.lua). Its SSH session goes
through the system's ssh program, which asks for the password on the console, so this script
never sees it. Python 3 standard library only.

This checks the commands and replies. It does not check the Core's own SSH client.

usage: python tests/live/apc.py IP USER                  read only
       python tests/live/apc.py IP USER --switch N       switch outlet N, wait 8 s, switch it back

Only outlet N can be switched: the plugin's Controllable Outlets property is set to N.
"""
import argparse, json, os, queue, shutil, subprocess, sys, threading, time

parser = argparse.ArgumentParser()
parser.add_argument("ip")
parser.add_argument("user")
parser.add_argument("--switch", type=int, metavar="N")
args = parser.parse_args()

# Outlet 0 does not exist, so a read-only run locks every outlet.
locked_to = args.switch if args.switch is not None else 0
lua = shutil.which("lua5.3") or shutil.which("lua53") or "lua"
# APC_SSH_CMD (a JSON list) replaces ssh, for testing this script against a fake PDU.
fake = os.environ.get("APC_SSH_CMD")
ssh_cmd = json.loads(fake) if fake else [
    "ssh", "-tt", "-o", "HostKeyAlgorithms=+ssh-rsa", "-o", "NumberOfPasswordPrompts=1",
    "-o", "PubkeyAuthentication=no", f"{args.user}@{args.ip}"]

p = subprocess.Popen(
    [lua, "tests/live/bridge.lua", "plugins/APC-Rack-PDU.qplug", args.ip,
     f"Controllable Outlets={locked_to}", "Debug=true", f"@Username={args.user}", "@Password=entered-in-ssh"],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, encoding="utf-8", bufsize=1)
lock = threading.Lock()
ctl, dumped, logged_in, ended = {}, queue.Queue(), threading.Event(), threading.Event()
ssh = None

def to_lua(line):
    with lock:
        try: p.stdin.write(line + "\n"); p.stdin.flush()
        except (BrokenPipeError, OSError): pass

def ssh_reader(sid):
    while True:
        data = os.read(ssh.stdout.fileno(), 4096)
        if not data: break
        if not logged_in.is_set():
            to_lua(f"CONNECTED {sid}")
            logged_in.set()
        to_lua(f"HEX {sid} {data.hex()}")
    ended.set()

def lua_out():
    global ssh
    for line in p.stdout:
        parts = line.rstrip("\n").split(" ")
        if parts[0] == "SSHOPEN" and ssh is None: # one session only: never log in twice
            ssh = subprocess.Popen(ssh_cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
            threading.Thread(target=ssh_reader, args=(parts[1],), daemon=True).start()
        elif parts[0] == "SSHSEND":
            try: ssh.stdin.write(bytes.fromhex(parts[2]))
            except OSError: ended.set()
        elif parts[0] == "SSHCLOSE": ended.set()
        elif parts[0] == "CTL":
            name, rest = line.rstrip("\n").split(" ", 2)[1:]
            value, text = rest.split(" string=", 1)
            ctl[name] = (value[len("value="):], text)
        elif parts[0] == "DUMPED": dumped.put(True)
        elif parts[0] == "LOG": print("  " + line.rstrip("\n")[4:], flush=True)
    ended.set()

def run(seconds):
    """Advance the plugin's clock in real time, then read its controls."""
    stop = time.time() + seconds
    while time.time() < stop and not ended.is_set():
        time.sleep(0.05)
        to_lua("TICK 0.05")
    to_lua("DUMP")
    dumped.get(timeout=5)
    return not ended.is_set()

def is_on(n): return float(ctl[f"Outlet{n}On"][0]) != 0

def switch(n, on):
    print(f"Switching outlet {n} {'ON' if on else 'OFF'}", flush=True)
    to_lua(f"SET  Outlet{n}On Boolean {'true' if on else 'false'}")
    # Polling reads the state back from the PDU, so this is not just the button position.
    good = run(8) and is_on(n) == on and ctl["LastError"][1] == ""
    print(f"  {'OK' if good else 'FAILED'} {ctl['LastError'][1]}", flush=True)
    return good

def main():
    threading.Thread(target=lua_out, daemon=True).start()
    # The plugin's clock is stopped here, so typing the password slowly cannot time out.
    while not logged_in.wait(0.2):
        if ended.is_set():
            print("SSH ended before login finished.")
            return 1
    if not run(8) or ctl["Status"][0] not in ("0", "0.0"):
        print("Not online:", ctl.get("Status"))
        return 1
    print(f"Model {ctl['Model'][1]}, load {ctl['Current'][0]} A")
    n = 1
    while f"Outlet{n}On" in ctl:
        print(f"  Outlet {n}: {'ON ' if is_on(n) else 'OFF'} {ctl[f'Outlet{n}Name'][1]}")
        n += 1
    if args.switch is None:
        return 0
    if not 1 <= args.switch < n:
        print("No such outlet.")
        return 1
    before = is_on(args.switch)
    changed = restored = False
    try:
        changed = switch(args.switch, not before)
    finally:
        restored = not ended.is_set() and switch(args.switch, before)
        if not restored:
            print(f"WARNING: check outlet {args.switch}: it started {'ON' if before else 'OFF'} and may not be back.")
    return 0 if changed and restored else 1

try:
    code = main()
finally:
    to_lua("QUIT")
    if ssh: ssh.terminate()
    try: p.wait(3)
    except subprocess.TimeoutExpired: p.kill()
sys.exit(code)
