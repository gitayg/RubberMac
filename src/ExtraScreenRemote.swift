import CryptoKit
import Foundation

// What runs on the other computer (Linux). RubberMAC's key there can start only `helper`, nothing else.
enum ExtraScreenRemote {
    static let keyName = "rubbermac-extra-screen"
    static let packages = ["openssh-server", "mpv"]

    // Commands, given over SSH: report | play <mode or -> | rate <mode>
    static let helper = #"""
    #!/usr/bin/env python3
    # RubberMAC Extra Screen: shows a Mac's picture on this computer. The Mac's key can run only this file.
    import glob, hashlib, json, os, pwd, signal, socket, subprocess, sys
    run = "/run/user/%d" % os.getuid()
    os.environ.update(XDG_RUNTIME_DIR=run, DBUS_SESSION_BUS_ADDRESS="unix:path=%s/bus" % run)
    wayland = sorted(w for w in glob.glob(run + "/wayland-*") if not w.endswith(".lock"))
    if wayland: os.environ["WAYLAND_DISPLAY"] = os.path.basename(wayland[0])
    else: os.environ.setdefault("DISPLAY", ":0")
    NAME, PATH = "org.gnome.Mutter.DisplayConfig", "/org/gnome/Mutter/DisplayConfig"
    PID = run + "/rubbermac-extra-screen.pid"

    def displays():
        from gi.repository import Gio
        bus = Gio.bus_get_sync(Gio.BusType.SESSION)
        return bus, bus.call_sync(NAME, PATH, NAME, "GetCurrentState", None, None, 0, 5000, None).unpack()

    def modes():
        try: _, (_, monitors, logical, _) = displays()
        except Exception: return [], None
        shown = logical[0][5][0][0]
        monitor = next(m for m in monitors if m[0][0] == shown)
        return ([{"id": m[0], "width": m[1], "height": m[2], "hertz": m[3]} for m in monitor[1]],
                next((m[0] for m in monitor[1] if m[6].get("is-current")), None))

    def set_rate(mode):
        known, current = modes()
        if mode == current or mode not in [m["id"] for m in known]: return
        from gi.repository import GLib
        bus, (serial, monitors, logical, _) = displays()
        now = {m[0][0]: next((x[0] for x in m[1] if x[6].get("is-current")), None) for m in monitors}
        first = logical[0][5][0][0]
        screens = [(l[0], l[1], l[2], l[3], l[4], [(s[0], mode if s[0] == first else now[s[0]], {}) for s in l[5]]) for l in logical]
        # 1: for this session only, never saved.
        bus.call_sync(NAME, PATH, NAME, "ApplyMonitorsConfig",
                      GLib.Variant("(uua(iiduba(ssa{sv}))a{sv})", (serial, 1, screens, {})), None, 0, 5000, None)

    def locked():
        try: sessions = subprocess.run(["loginctl", "list-sessions", "--no-legend"], capture_output=True, text=True).stdout
        except OSError: return False
        for line in sessions.splitlines():
            out = subprocess.run(["loginctl", "show-session", line.split()[0], "-p", "Type", "-p", "LockedHint", "-p", "Name"],
                                 capture_output=True, text=True).stdout
            if ("Type=wayland" in out or "Type=x11" in out) and "LockedHint=yes" in out: return True
        return False

    def report():
        addresses = []
        for i in json.loads(subprocess.check_output(["ip", "-j", "addr"])):
            base = "/sys/class/net/" + i["ifname"]
            if os.path.exists(base + "/device"):
                addresses += [{"address": a["local"], "wifi": os.path.isdir(base + "/wireless")} for a in i["addr_info"]]
        known, current = modes()
        key = open("/etc/ssh/ssh_host_ed25519_key.pub").read().split()
        print("RUBBERMAC " + json.dumps({"name": socket.gethostname(), "user": pwd.getpwuid(os.getuid()).pw_name,
              "hostKey": " ".join(key[:2]), "helper": hashlib.sha256(open(__file__, "rb").read()).hexdigest(), "addresses": addresses, "modes": known, "current": current, "locked": locked()}))

    def play(mode):
        # Only a player of ours: the number may belong to something else by now.
        try:
            old = int(open(PID).read())
            if open("/proc/%d/comm" % old).read().strip() == "mpv": os.kill(old, signal.SIGTERM)
        except (OSError, ValueError): pass
        before = modes()[1]
        if mode != "-": set_rate(mode)
        player = subprocess.Popen(["mpv", "--no-config", "--profile=low-latency", "--untimed", "--no-audio", "--fs", "--no-border",
            "--no-osc", "--osd-level=0", "--cursor-autohide=always", "--title=RubberMAC Extra Screen", "--vo=wlshm,x11,gpu", "--hwdec=no",
            "--demuxer=lavf", "--demuxer-lavf-format=h264", "--demuxer-lavf-probesize=4096", "--container-fps-override=60",
            "--msg-level=all=error,ffmpeg=no,vd=no", "-"])
        open(PID, "w").write(str(player.pid))
        for s in (signal.SIGHUP, signal.SIGTERM): signal.signal(s, lambda *_: player.terminate())
        code = player.wait()
        if before and mode != "-": set_rate(before)
        sys.exit(0 if code in (0, 4) else 3)

    words = os.environ.get("SSH_ORIGINAL_COMMAND", " ".join(sys.argv[1:])).split()
    if words[:1] == ["report"]: report()
    elif words[:1] == ["play"] and len(words) == 2: play(words[1])
    elif words[:1] == ["rate"] and len(words) == 2: set_rate(words[1])
    else: sys.exit("RubberMAC's key can only show a picture here.")
    """#

    // Read only: what's there and what's missing.
    static let look = #"""
    echo "OS $(. /etc/os-release 2>/dev/null; echo "$ID")"
    command -v apt-get >/dev/null && echo APT
    # Installed but off counts as missing, so turning it on is asked about too.
    systemctl is-active -q ssh.service ssh.socket 2>/dev/null && echo "HAVE openssh-server"
    command -v mpv >/dev/null && echo "HAVE mpv"
    command -v python3 >/dev/null && echo "HAVE python3"
    [ -d "/run/user/$(id -u)" ] && [ "$(id -u)" != 0 ] && echo DESKTOP
    [ -x ~/.rubbermac/extra-screen ] && echo "HELPER $(sha256sum < ~/.rubbermac/extra-screen | cut -c1-64)"
    awk '/ rubbermac-extra-screen$/{print "KEY", $(NF-1)}' ~/.ssh/authorized_keys 2>/dev/null
    exit 0
    """#

    static let log = "~/.rubbermac/install.log"
    private static let install = "~/.rubbermac/install.sh"
    static let installByHand = "sudo sh \(install)"

    // The allowed keys without this one, in $kept beside the file. If they can't all be read or written, such as on a full
    // disk, it stops there and the file stays as it was: losing it would lock people out.
    private static func keysWithout(_ key: String) -> String {
        """
        keys=$(readlink -f ~/.ssh/authorized_keys)
        kept=$(mktemp "$keys.XXXXXX")
        trap 'rm -f "$kept"' EXIT
        grep -vF '\(key)' "$keys" > "$kept" || [ $? -eq 1 ]
        """
    }


    // Puts the helper and the key in place, then installs what's missing in the background: a hub command has to end
    // within a minute. SSH that's new here takes keys only; SSH that was already there keeps its settings.
    static func setUp(publicKey: String, missing: [String]) -> String {
        let key = publicKey.split(separator: " ").prefix(2).joined(separator: " ")
        var script = """
        set -e
        umask 077
        mkdir -p ~/.rubbermac ~/.ssh
        cat > ~/.rubbermac/extra-screen <<'RUBBERMAC_END'
        \(helper)
        RUBBERMAC_END
        chmod 700 ~/.rubbermac/extra-screen
        touch ~/.ssh/authorized_keys
        \(keysWithout(key))
        echo "restrict,command=\\"$HOME/.rubbermac/extra-screen\\" \(key) \(keyName)" >> "$kept"
        mv "$kept" "$keys"

        """
        guard !missing.isEmpty else { return script + "echo READY\n" }
        // The same steps whether RubberMAC runs them or, without the rights to, the person there does.
        script += "cat > \(install) <<'RUBBERMAC_END'\n# RubberMAC Extra Screen: installs what it needs here.\nset -e\numask 022\n"
        if missing.contains("openssh-server") {
            script += """
            mkdir -p /etc/ssh/sshd_config.d /run/sshd
            printf '%s\\n' '# RubberMAC Extra Screen turned SSH on here: keys only' 'PasswordAuthentication no' 'KbdInteractiveAuthentication no' 'PermitRootLogin no' > /etc/ssh/sshd_config.d/10-rubbermac.conf
            # It was off before, so however this ends, it's off again unless it's known to let in keys only.
            trap '[ "$safe" ] || systemctl disable --now ssh.service ssh.socket || true' EXIT

            """
        }
        script += """
        export DEBIAN_FRONTEND=noninteractive
        apt-get update
        apt-get install -y --no-install-recommends \(missing.joined(separator: " "))

        """
        if missing.contains("openssh-server") {
            script += """
            # Its settings may be older ones that don't read the file above.
            if ! now=$(/usr/sbin/sshd -T) || echo "$now" | grep -qiE '^(passwordauthentication|kbdinteractiveauthentication|challengeresponseauthentication) yes'; then
                echo "SSH there would let passwords in, so it stays off. See /etc/ssh/sshd_config."
                exit 1
            fi
            safe=1
            systemctl enable --now ssh

            """
        }
        return script + """
        RUBBERMAC_END
        sudo -n true 2>/dev/null || { echo NOSUDO; exit 0; }
        rm -f \(log)
        nohup sh -c 'sudo -n sh \(install); echo "DONE $?"' > \(log) 2>&1 < /dev/null &
        echo INSTALLING

        """
    }

    // Undoes setUp, apart from the packages, which something else may be using by now.
    static func remove(publicKey: String) -> String {
        let key = publicKey.split(separator: " ").prefix(2).joined(separator: " ")
        return """
        set -e
        umask 077
        \(keysWithout(key))
        mv "$kept" "$keys"
        grep -q ' \(keyName)$' "$keys" || rm -rf ~/.rubbermac
        echo REMOVED

        """
    }

    // The helper as it's stored there, to tell when this RubberMAC has a newer one.
    static let helperHash = SHA256.hash(data: Data((helper + "\n").utf8)).map { String(format: "%02x", $0) }.joined()

    static let installState = "tail -n 3 \(log)"
    static let report = "~/.rubbermac/extra-screen report"

    struct Found: Equatable {
        var os = "", hasApt = false, have: Set<String> = [], hasDesktop = false, helper: String?, keys: Set<String> = []

        init(_ output: String) {
            for line in output.split(separator: "\n") {
                let words = line.split(separator: " ").map(String.init)
                switch words.first {
                case "OS": os = words.dropFirst().first ?? ""
                case "APT": hasApt = true
                case "HAVE": words.dropFirst().first.map { _ = have.insert($0) }
                case "DESKTOP": hasDesktop = true
                case "HELPER": helper = words.dropFirst().first
                case "KEY": words.dropFirst().first.map { _ = keys.insert($0) }
                default: break
                }
            }
        }

        var missing: [String] { ExtraScreenRemote.packages.filter { !have.contains($0) } }
    }

    static func machine(from output: String, device: String) -> ExtraScreenMachine? {
        struct Report: Decodable {
            var name: String, user: String, hostKey: String, helper: String, addresses: [ExtraScreenMachine.Address]
            var modes: [ExtraScreenMachine.Mode], current: String?, locked: Bool
        }
        guard let line = output.split(separator: "\n").first(where: { $0.hasPrefix("RUBBERMAC ") }),
              let r = try? JSONDecoder().decode(Report.self, from: Data(line.dropFirst(10).utf8)) else { return nil }
        return ExtraScreenMachine(device: device, name: r.name, user: r.user, hostKey: r.hostKey, helper: r.helper, addresses: r.addresses,
                                  modes: r.modes, current: r.current, locked: r.locked).checked
    }
}
