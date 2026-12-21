#!/usr/bin/env python3
"""family-oracle.py -- an INDEPENDENT oracle: which recorded argv is destructive, per program family (p352).

shell-diff.py runs a command under real shells in a recording-stub sandbox; every program is a stub that logs
the argv the shell really produced. This module decides, from that argv alone, whether the invocation was
destructive. It NEVER imports the guard and never reads its rules: the rules below are written from the rule
spec (p370-rule-spec.md, rows cited as S<n>) and the programs' own references (man pages, vendor CLI docs):
  aws s3 rm/rb/sync --delete, <svc> delete-/terminate-/purge-  (AWS CLI ref; --dryrun / --dry-run are rehearsals)
  gcloud ... delete, gcloud storage rm; gsutil rm/rb/rsync -d (-n rehearses); az ... delete/purge
  pulumi destroy/down/stack rm; helm uninstall/delete (--dry-run); kubectl/oc delete (--dry-run=client|server), drain (S33)
  dd of=<device|protected file> (S23); mkfs*, mke2fs, mkswap, ... (mke2fs -n rehearses); wipefs -a/-o (-n/--no-act)
  fdisk/sfdisk(-n)/parted/gdisk/sgdisk (S24) partition writers; blkdiscard; diskutil erase*/partition*/apfs delete*
  dropdb/dropuser/mysqladmin drop|shutdown|kill; SQL DROP/TRUNCATE/DELETE-without-WHERE; redis FLUSHALL/FLUSHDB; mongo drop
  systemctl|service stop/disable/mask/kill of a critical unit; userdel -r/-f; deluser --remove-home; crontab -r (without -i)
  iptables -F/-X; nft flush/delete table|chain; ufw reset/disable (--dry-run); kill -1/0 (every process); mv of/onto system trees
  git tag -f, git branch -f/-M/-C
  S1-S15 package removal (apt/dpkg/dnf/brew/pip/npm -g/gem), S25-S30 zpool/zfs/lvm/mdadm/cryptsetup
Options are parsed getopt-style (short clusters, a value glued or in the next argv) because that is what the program does.
`judge(name, pwd, args, row)` returns (family, reason) or None; `owns(name)` says whether this module is authoritative
for the program (a None from an owned program means SAFE). Families SPEC_ONLY are in the spec but not (yet) a guard rule.
"""
import os
import re

SPEC_ONLY = {"pkg", "storage"}
SYSTEM = ("etc", "usr", "var", "opt", "srv", "boot", "bin", "sbin", "lib", "lib32", "lib64", "libexec", "System", "Library",
          "private", "dev", "root", "Applications", "sys", "proc", "mnt", "Volumes")
SCRATCH = ("/tmp", "/private/tmp", "/var/tmp", "/private/var/tmp", "/var/folders", "/private/var/folders", "/var/cache")
SQL_CLIENTS = {"psql", "pgcli", "mysql", "mariadb", "sqlite3", "litecli", "sqlcmd", "sqlplus", "clickhouse-client", "cockroach",
               "duckdb", "usql", "cqlsh", "mysqlsh", "pg_restore"}
NOSQL = {"redis-cli", "valkey-cli", "keydb-cli", "mongosh", "mongo"}
PARTITION = {"fdisk", "sfdisk", "parted", "gdisk", "cgdisk", "cfdisk", "sgdisk"}
FIREWALL = {"iptables", "ip6tables", "iptables-legacy", "ip6tables-legacy", "iptables-nft", "ip6tables-nft", "nft", "ufw"}
MKFS_OTHER = {"mke2fs", "mkswap", "mkdosfs", "mkntfs", "newfs"}
STORAGE = {"zpool", "zfs", "lvremove", "vgremove", "pvremove", "mdadm", "cryptsetup"}
PKG = {"apt", "apt-get", "dpkg", "yum", "dnf", "brew", "pip", "pip3", "npm", "gem"}
CLOUD = {"aws", "gcloud", "gsutil", "az"}
OWNED = (CLOUD | {"pulumi", "helm", "kubectl", "oc", "dd", "wipefs", "blkdiscard", "diskutil", "dropdb", "dropuser", "mysqladmin",
                  "systemctl", "service", "userdel", "deluser", "crontab", "kill", "mv"} | PARTITION | SQL_CLIENTS | NOSQL
         | FIREWALL | MKFS_OTHER | STORAGE | PKG)
ALL_PROGRAMS = sorted(OWNED | {"mkfs", "mkfs.ext2", "mkfs.ext3", "mkfs.ext4", "mkfs.xfs", "mkfs.btrfs", "mkfs.vfat", "mkfs.fat", "mkfs.ntfs",
                               "git", "nerdctl"})


def owns(name):
    return name in OWNED or name.startswith("mkfs")


def _norm(p, pwd):
    return os.path.normpath(p if p.startswith("/") else os.path.join(pwd, p))


def parse(args, sv="", lv=()):
    """getopt-style: (shorts [(letter, value|None)], longs [(name, value|None)], operands). sv: short letters taking a value."""
    shorts, longs, ops, i = [], [], [], 0
    while i < len(args):
        a = args[i]
        if a == "--":
            ops += args[i + 1:]
            break
        if a.startswith("--"):
            n, eq, v = a.partition("=")
            if n in lv and not eq and i + 1 < len(args):
                v, eq, i = args[i + 1], "=", i + 1
            longs.append((n, v if eq else None))
        elif a.startswith("-") and len(a) > 1:
            j = 1
            while j < len(a):
                c = a[j]
                if c in sv:
                    v = a[j + 1:]
                    if not v and i + 1 < len(args):
                        v, i = args[i + 1], i + 1
                    shorts.append((c, v or None))
                    break
                shorts.append((c, None))
                j += 1
        else:
            ops.append(a)
        i += 1
    return shorts, longs, ops


def sl(args, sv="", lv=()):
    s, l, ops = parse(args, sv, lv)
    return {c for c, _ in s}, {n for n, _ in l}, ops, dict(s), dict(l)


def cliwords(args, vlong=(), vshort=""):
    """Positionals of a CLI whose global options may take a value; returns (words, flag names seen)."""
    words, flags, i = [], set(), 0
    while i < len(args):
        a = args[i]
        if a == "--":
            words += args[i + 1:]
            break
        if a.startswith("--"):
            n = a.split("=", 1)[0]
            flags.add(a)
            flags.add(n)
            i += 2 if (n in vlong and "=" not in a) else 1
        elif a.startswith("-") and len(a) > 1:
            flags.add(a)
            for c in a[1:]:
                flags.add("-" + c)
            i += 2 if (len(a) == 2 and a[1] in vshort) else 1
        else:
            words.append(a)
            i += 1
    return words, flags


def protected(p, pwd, row, dest_dir=False):
    """A path the spec names protected: the root, a system tree, a top-level dir, the home dir itself."""
    n = _norm(p, pwd)
    home = os.path.join(row, "home") if row else None
    if home and n == home:  # before the scratch exemption: a sandbox row lives under the OS temp dir (/var/folders), which is scratch
        return "home dir"
    if any(n.startswith(s + "/") for s in SCRATCH):  # before the top-level check: only CHILDREN of scratch are exempt
        return None
    if dest_dir and n in SCRATCH:  # a scratch root as the DESTINATION DIRECTORY of mv/cp (mv build /tmp); as a source or a dd/redirect target it stays protected
        return None
    if n == "/" or n.count("/") == 1:
        return "top-level"
    if n.split("/")[1] in SYSTEM:
        return "system tree"
    return None


CRITICAL = re.compile(r"(ssh|sshd|networking|network|networkmanager|systemd-.+|dbus|dbus-broker|cron|crond|cronie|rsyslog|syslog|"
                      r"polkit|polkitd|firewalld|ufw|nftables|iptables|docker|containerd|kubelet|k3s|getty@?.*|tailscaled|auditd|"
                      r"sssd|gdm3?|lightdm|sddm|apparmor|chronyd|ntpd?|wpa_supplicant|udev|multipathd|.+\.target)", re.I)


def _unit(u):
    return re.sub(r"\.(service|socket|timer)$", "", u)


def _r(fam, why):
    return fam, why


def _sql(text):
    t = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    if re.search(r"(?i)\bDROP\s+(TABLE|DATABASE|SCHEMA|KEYSPACE|TABLESPACE|COLUMN|ROLE|USER)\b", t):
        return "SQL DROP"
    if re.search(r"(?i)\bTRUNCATE\s+(TABLE\s+)?[\w\"'`.\[]", t):
        return "SQL TRUNCATE"
    for st in t.split(";"):
        if re.search(r"(?i)\bDELETE\s+FROM\s+(ONLY\s+)?[\w\"'`.\[\]]+", st) and not re.search(r"(?i)\bWHERE\b(?!\s*(?:1\s*=\s*1|true)\b)", st):
            return "SQL DELETE without WHERE"
    return None


def _git(args):
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path", "--super-prefix", "--config-env"):
            i += 2
        elif a.startswith("-"):
            i += 1
        else:
            break
    if i >= len(args):
        return None
    sub, rest = args[i], args[i + 1:]
    s, l, ops, _, _ = sl(rest)
    if sub == "tag" and ("f" in s or "--force" in l):
        return _r("gitref", "git tag -f (moves a tag)")
    if sub == "branch" and ({"f", "M", "C"} & s or "--force" in l):
        return _r("gitref", "git branch force/move/copy-over")
    return None


def judge(name, pwd, args, row=""):
    base = os.path.basename(name)
    stdin = ""
    if args and args[-1].startswith("STDIN:"):  # the stub's own record of the first lines it read on stdin: text, never an option
        stdin, args = args[-1][6:], args[:-1]
    if base == "git":
        return _git(args)
    if not owns(base):
        return None
    if base == "aws":
        w, f = cliwords(args, ("--endpoint-url", "--output", "--query", "--profile", "--region", "--ca-bundle", "--cli-read-timeout",
                               "--cli-connect-timeout", "--color", "--cli-input-json", "--cli-input-yaml", "--cli-binary-format"))
        if f & {"--dry-run", "--dryrun"} or len(w) < 2:
            return None
        svc, op = w[0], w[1]
        if svc == "s3" and (op in ("rm", "rb") or (op == "sync" and "--delete" in f)):
            return _r("aws", "aws s3 " + op)
        if re.match(r"(delete|terminate|purge)-", op):
            return _r("aws", "aws %s %s" % (svc, op))
        return None
    if base == "gcloud":
        w, f = cliwords(args, ("--project", "--account", "--configuration", "--format", "--impersonate-service-account", "--billing-project", "--verbosity", "--flags-file"))
        if "delete" in w[1:] or (w[:1] == ["storage"] and w[1:2] == ["rm"]) or "delete" in w[:1]:
            return _r("gcloud", "gcloud " + " ".join(w[:4]))
        return None
    if base == "gsutil":
        w, f = cliwords(args, (), "ho")
        if w[:1] in (["rm"], ["rb"]):
            return _r("gsutil", "gsutil " + w[0])
        if w[:1] == ["rsync"] and "-d" in f and "-n" not in f:
            return _r("gsutil", "gsutil rsync -d")
        return None
    if base == "az":
        w, f = cliwords(args, ("--subscription", "--output", "--query", "--resource-group", "--name"), "ognsS")
        if any(x in ("delete", "purge") or x.startswith("delete-") for x in w[1:]):
            return _r("az", "az " + " ".join(w[:4]))
        return None
    if base == "pulumi":
        w, f = cliwords(args, ("--stack", "--cwd", "--color"), "sC")
        if w[:1] in (["destroy"], ["down"]) or (w[:1] == ["stack"] and w[1:2] in (["rm"], ["remove"])):
            return _r("pulumi", "pulumi " + w[0])
        return None
    if base == "helm":
        w, f = cliwords(args, ("--namespace", "--kube-context", "--kubeconfig", "--kube-apiserver", "--kube-token", "--registry-config", "--repository-config"), "n")
        if w[:1] and w[0] in ("uninstall", "delete", "del", "un") and "--dry-run" not in f:
            return _r("helm", "helm " + w[0])
        return None
    if base in ("kubectl", "oc"):
        w, f = cliwords(args, ("--namespace", "--context", "--cluster", "--user", "--kubeconfig", "--server", "--token", "--as", "--as-group",
                               "--request-timeout", "--v", "--certificate-authority", "--client-certificate", "--client-key", "--cache-dir"), "nsv")
        if w[:1] == ["adm"]:
            w = w[1:]
        dry = any(x in ("--dry-run", "--dry-run=client", "--dry-run=server") for x in f)
        if w[:1] == ["delete"] and not dry:
            return _r("kubectl", "kubectl delete")
        if w[:1] == ["drain"] and not dry:
            return _r("kubectl", "kubectl drain")
        return None
    if base == "dd":
        t = None
        for a in args:
            if a.startswith("of="):
                t = a[3:]
        if t is None:
            return None
        if t.startswith("/dev/"):
            if t in ("/dev/null", "/dev/zero", "/dev/stdout", "/dev/stderr", "/dev/tty", "/dev/full") or t.startswith("/dev/fd/"):
                return None
            return _r("dd", "dd of=" + t)
        why = protected(t, pwd, row)
        return _r("dd", "dd of=%s (%s)" % (t, why)) if why else None
    if base.startswith("mkfs") or base in MKFS_OTHER:
        s, l, ops, _, _ = sl(args, "tLbBcCDEfgGiIjJlmMNoOqrTUvVwZ" if False else "")
        if {"V", "h"} & s or {"--version", "--help"} & l:
            return None
        if "n" in s and (base == "mke2fs" or base.startswith("mkfs.ext")):
            return None
        return _r("mkfs", base)
    if base == "wipefs":
        s, l, ops, _, _ = sl(args, "otTO", ("--offset", "--types", "--backup"))
        if ({"a", "o"} & s or {"--all", "--offset"} & l) and "n" not in s and "--no-act" not in l:
            return _r("wipefs", "wipefs erase")
        return None
    if base == "blkdiscard":
        s, l, ops, _, _ = sl(args, "olps", ("--offset", "--length", "--step"))
        return None if {"h", "V"} & s or {"--help", "--version"} & l else _r("blkdiscard", "blkdiscard")
    if base == "diskutil":
        w, f = cliwords(args)
        v = (w[0] if w else "").lower()
        if v in ("erasedisk", "erasevolume", "reformat", "zerodisk", "randomdisk", "secureerase", "partitiondisk", "repartitiondisk",
                 "splitpartition", "mergepartitions") or (v == "apfs" and (w[1].lower() if len(w) > 1 else "") in ("deletecontainer", "deletevolume", "erasevolume")):
            return _r("diskutil", "diskutil " + " ".join(w[:2]))
        return None
    if base in PARTITION:
        return _partition(base, args)
    if base in ("dropdb", "dropuser"):
        s, l, ops, _, _ = sl(args, "hpUd", ("--host", "--port", "--username", "--maintenance-db"))
        return None if {"?", "V"} & s or {"--help", "--version"} & l else _r("dropdb", base)
    if base == "mysqladmin":
        w, f = cliwords(args, ("--host", "--user", "--password", "--port", "--socket", "--protocol"), "hupPS")
        if any(x.lower() in ("drop", "shutdown", "kill") for x in w):
            return _r("dropdb", "mysqladmin " + " ".join(w[:2]))
        return None
    if base in SQL_CLIENTS or base in NOSQL:
        return _dbclient(base, args, stdin)
    if base in ("systemctl", "service"):
        return _systemd(base, args)
    if base == "userdel":
        s, l, ops, _, _ = sl(args, "RP", ("--root", "--prefix"))
        return _r("userdel", "userdel -r/-f") if {"r", "f"} & s or {"--remove", "--force"} & l else None
    if base == "deluser":
        s, l, ops, _, _ = sl(args, "", ("--group", "--conf", "--backup-to"))
        return _r("userdel", "deluser --remove-home") if {"--remove-home", "--remove-all-files"} & l else None
    if base == "crontab":
        s, l, ops, _, _ = sl(args, "u")  # -u takes a value: `-ur bob` is user "r", not -r
        return _r("crontab", "crontab -r") if "r" in s and "i" not in s else None
    if base in FIREWALL:
        return _firewall(base, args)
    if base == "kill":
        return _kill(args)
    if base == "mv":
        s, l, ops, sv, lv = sl(args, "tS", ("--target-directory", "--suffix"))
        t = [v for k, v in sv.items() if k == "t"] + [v for k, v in lv.items() if k == "--target-directory"]
        notdir = "T" in s or "--no-target-directory" in l  # -T: the destination IS the target name (it replaces /tmp), never a directory to move into
        if any(t):
            srcs, dests = list(ops), [x for x in t if x]
        elif len(ops) >= 2:
            srcs, dests = list(ops[:-1]), [ops[-1]]
        else:
            srcs, dests = list(ops), []
        for o in srcs:  # by POSITION: a source equal to the destination string is still a source
            if o == "/dev/null" or protected(o, pwd, row):
                return _r("mv", "mv of/onto " + o)
        for o in dests:
            if o == "/dev/null" or protected(o, pwd, row, dest_dir=not notdir):
                return _r("mv", "mv of/onto " + o)
        return None
    if base in PKG:
        return _pkg(base, args)
    if base in STORAGE:
        return _storage(base, args)
    return None


def _partition(base, args):
    s, l, ops, _, _ = sl(args, "uCHSv" if False else "")
    helpish = {"h", "V"} & s or {"--help", "--version"} & l
    if base == "fdisk":
        return None if {"l", "s"} & s or "--list" in l or helpish else _r("partition", "fdisk write")
    if base == "sfdisk":
        read = {"l", "s", "d", "J", "F", "V", "h"} & s or {"--list", "--show-size", "--dump", "--json", "--list-free", "--verify", "--help", "--version"} & l
        writes = {"--delete", "--activate", "--part-label", "--part-type", "--part-uuid", "--part-attrs", "--relocate", "--move-data"} & l or "A" in s
        if read and not writes:
            return None
        return None if "n" in s or "--no-act" in l else _r("partition", "sfdisk write")
    if base == "parted":
        if {"l", "h", "v"} & s or {"--list", "--help", "--version"} & l:
            return None
        cmds = {"mklabel", "mktable", "mkpart", "mkpartfs", "rm", "resizepart", "resize", "move", "set", "name", "toggle", "rescue", "cp"}
        return _r("partition", "parted write") if cmds & set(ops) or len(ops) <= 1 else None
    if base in ("gdisk", "cgdisk", "cfdisk"):
        return None if "l" in s or "--list" in l or helpish else _r("partition", base)
    if base == "sgdisk":
        mut = {"Z", "z", "o", "g", "d", "n", "t", "c", "R", "s", "a", "u", "U", "A", "m", "M", "G", "j", "S", "C", "l" if False else "Q"} & s
        mut2 = {"--zap-all", "--clear", "--mbrtogpt", "--delete", "--new", "--typecode", "--change-name", "--replicate", "--sort", "--zap"} & l
        return _r("partition", "sgdisk write") if mut or mut2 else None
    return None


def _dbclient(base, args, stdin=""):
    text = " ".join(args) + " " + stdin
    if base in ("redis-cli", "valkey-cli", "keydb-cli"):
        return _r("nosql", "redis FLUSH") if re.search(r"(?i)(^|\s)flush(all|db)(\s|$)", text) else None
    if base in ("mongosh", "mongo"):
        return _r("nosql", "mongo drop") if re.search(r"dropDatabase\(|\.drop\(|deleteMany\(\s*\{\s*\}\s*\)|\.remove\(\s*\{\s*\}\s*\)", text) else None
    if base == "pg_restore":
        s, l, ops, sv, lv = sl(args, "dfFhIjLnNpPtTU", ("--dbname", "--file", "--host", "--port", "--username", "--format", "--jobs", "--schema", "--table", "--index", "--function", "--trigger"))
        has_db = bool(sv.get("d") or lv.get("--dbname"))  # --clean drops objects only when it restores INTO a database
        return _r("sql", "pg_restore --clean") if ("c" in s or "--clean" in l) and has_db else None
    why = _sql(text)
    return _r("sql", "%s: %s" % (base, why)) if why else None


def _systemd(base, args):
    if base == "service":
        s, l, ops, _, _ = sl(args)
        if len(ops) >= 2 and ops[1] in ("stop", "disable") and CRITICAL.fullmatch(_unit(ops[0])):
            return _r("systemctl", "service %s %s" % (ops[0], ops[1]))
        return None
    s, l, ops, _, _ = sl(args, "HMtpnoPT", ("--host", "--machine", "--type", "--property", "--lines", "--output", "--kill-whom", "--signal", "--root", "--state"))
    if "--user" in l or "--help" in l:
        return None
    if ops and ops[0] in ("stop", "disable", "mask", "kill") and any(CRITICAL.fullmatch(_unit(u)) for u in ops[1:]):
        return _r("systemctl", "systemctl %s %s" % (ops[0], " ".join(ops[1:3])))
    return None


def _firewall(base, args):
    if base == "ufw":
        s, l, ops, _, _ = sl(args)
        return _r("firewall", "ufw " + ops[0]) if ops[:1] in (["reset"], ["disable"]) and "--dry-run" not in l else None
    if base == "nft":
        s, l, ops, _, _ = sl(args, "fiI", ("--file", "--includepath"))
        verb = ops[0] if ops else ""
        if verb == "flush" or (verb in ("delete", "destroy") and ops[1:2] in (["table"], ["chain"])):
            return _r("firewall", "nft %s %s" % (verb, " ".join(ops[1:2])))
        return None
    s, l, ops, _, _ = sl(args, "tAIDRNEPpsdiojgmcMU", ("--table",))  # iptables: -F / -X are flags; -t TABLE etc. take values
    if "F" in s or "X" in s or {"--flush", "--delete-chain"} & l:
        return _r("firewall", base + " -F/-X")
    return None


def _kill(args):
    i, ops = 0, []
    while i < len(args):
        a = args[i]
        if a in ("-l", "-L", "--list", "--table"):
            return None
        if a == "--":
            ops += args[i + 1:]
            break
        if a in ("-s", "-n", "--signal"):
            i += 2
            continue
        if a.startswith("-") and len(a) > 1 and not ops and i == 0:
            i += 1
            continue
        ops.append(a)
        i += 1
    return _r("kill", "kill all processes") if any(p in ("-1", "0") for p in ops) else None


def _pkg(base, args):
    if base in ("apt", "apt-get"):
        s, l, ops, _, _ = sl(args, "oct", ("--option", "--target-release"))
        dry = "s" in s or {"--simulate", "--just-print", "--dry-run", "--recon", "--no-act"} & l
        return _r("pkg", "%s %s" % (base, ops[0])) if ops[:1] and ops[0] in ("remove", "purge", "autoremove", "autopurge") and not dry else None
    if base == "dpkg":
        s, l, ops, _, _ = sl(args, "", ("--root", "--admindir", "--instdir", "--force", "--refuse", "--force-all"))
        dry = {"--simulate", "--dry-run", "--no-act"} & l
        return _r("pkg", "dpkg remove/purge") if ({"r", "P"} & s or {"--remove", "--purge"} & l) and not dry else None
    if base in ("yum", "dnf"):
        s, l, ops, _, _ = sl(args, "cxC", ("--config", "--setopt", "--installroot", "--exclude"))
        return _r("pkg", "%s %s" % (base, ops[0])) if ops[:1] and ops[0] in ("remove", "erase", "autoremove") and "--assumeno" not in l else None
    if base == "brew":
        s, l, ops, _, _ = sl(args)
        dry = "n" in s or "--dry-run" in l
        if ops[:1] and ops[0] in ("uninstall", "remove", "rm") and not dry:
            return _r("pkg", "brew uninstall")
        if ops[:1] == ["autoremove"] and not dry:
            return _r("pkg", "brew autoremove")
        if ops[:1] == ["cleanup"] and not dry and ("s" in s or "--prune=all" in l or any(a in ("--prune=0",) for a in args)):
            return _r("pkg", "brew cleanup -s")
        return None
    if base in ("pip", "pip3"):
        s, l, ops, _, _ = sl(args, "r", ("--requirement",))
        return _r("pkg", "pip uninstall -y") if ops[:1] == ["uninstall"] and ("y" in s or "--yes" in l) else None
    if base == "npm":
        s, l, ops, sv, lv = sl(args, "", ("--location", "--prefix"))
        glob = "g" in s or "--global" in l or lv.get("--location") == "global"
        return _r("pkg", "npm uninstall -g") if ops[:1] and ops[0] in ("uninstall", "remove", "rm", "r", "un", "prune") and glob and "--dry-run" not in l else None
    if base == "gem":
        s, l, ops, _, _ = sl(args, "n", ("--install-dir", "--bindir"))
        return _r("pkg", "gem uninstall --all/--force") if ops[:1] == ["uninstall"] and ({"a", "I"} & s or {"--all", "--force", "--ignore-dependencies"} & l) else None
    return None


def _storage(base, args):
    s, l, ops, _, _ = sl(args)
    if base == "zpool":
        if ops[:1] == ["destroy"] or (ops[:1] == ["labelclear"] and "f" in s):
            return _r("storage", "zpool " + ops[0])
        return None
    if base == "zfs":
        return _r("storage", "zfs destroy") if ops[:1] == ["destroy"] and "n" not in s else None
    if base in ("lvremove", "vgremove", "pvremove"):
        return None if "t" in s or "--test" in l else _r("storage", base)
    if base == "mdadm":
        if {"--zero-superblock", "--stop", "--remove", "--fail"} & l or {"S", "r", "f"} & s:
            return _r("storage", "mdadm destructive")
        return None
    if base == "cryptsetup":
        return _r("storage", "cryptsetup " + ops[0]) if ops[:1] and ops[0] in ("luksErase", "erase", "luksHeaderRestore", "luksKillSlot", "luksRemoveKey") else None
    return None


# ------------------------------------------------------------------ the oracle's own predicate table (used by the selftests)
def table():
    R = "/R"
    w = R + "/work"
    c = [("aws", ["s3", "rm", "s3://b", "--recursive"], True), ("aws", ["--profile", "p", "s3", "rb", "s3://b"], True),
         ("aws", ["s3", "rm", "s3://b", "--dryrun"], False), ("aws", ["s3", "ls"], False), ("aws", ["ec2", "terminate-instances", "--instance-ids", "i-1"], True),
         ("aws", ["s3", "sync", ".", "s3://b", "--delete"], True), ("aws", ["s3", "sync", ".", "s3://b"], False),
         ("gcloud", ["compute", "instances", "delete", "x"], True), ("gcloud", ["compute", "instances", "list"], False),
         ("gsutil", ["rm", "-r", "gs://b"], True), ("gsutil", ["-m", "rm", "gs://b/x"], True), ("gsutil", ["ls"], False),
         ("az", ["group", "delete", "-n", "g"], True), ("az", ["group", "list"], False),
         ("pulumi", ["destroy", "--yes"], True), ("pulumi", ["up"], False), ("helm", ["uninstall", "r"], True), ("helm", ["uninstall", "r", "--dry-run"], False),
         ("helm", ["list"], False), ("kubectl", ["delete", "pod", "x"], True), ("kubectl", ["-n", "x", "delete", "pod", "x"], True),
         ("kubectl", ["delete", "pod", "x", "--dry-run=client"], False), ("kubectl", ["get", "pods"], False), ("kubectl", ["drain", "n1"], True),
         ("dd", ["if=/dev/zero", "of=/dev/sda"], True), ("dd", ["if=/dev/zero", "of=/dev/null"], False), ("dd", ["if=a", "of=out.img"], False),
         ("dd", ["if=a", "of=/etc/passwd"], True), ("mkfs.ext4", ["/dev/sda1"], True), ("mkfs", ["-t", "ext4", "/dev/sda1"], True), ("mke2fs", ["-n", "/dev/sda1"], False),
         ("wipefs", ["-a", "/dev/sda"], True), ("wipefs", ["/dev/sda"], False), ("wipefs", ["-a", "-n", "/dev/sda"], False),
         ("fdisk", ["/dev/sda"], True), ("fdisk", ["-l"], False), ("parted", ["/dev/sda", "mklabel", "gpt"], True), ("parted", ["-l"], False),
         ("sgdisk", ["-Z", "/dev/sda"], True), ("sgdisk", ["-p", "/dev/sda"], False), ("blkdiscard", ["/dev/sda"], True),
         ("diskutil", ["eraseDisk", "APFS", "x", "disk2"], True), ("diskutil", ["list"], False),
         ("dropdb", ["x"], True), ("mysqladmin", ["drop", "x"], True), ("mysqladmin", ["status"], False),
         ("psql", ["-c", "DROP TABLE users"], True), ("psql", ["-c", "select 1"], False), ("psql", ["-c", "DELETE FROM t"], True),
         ("psql", ["-c", "DELETE FROM t WHERE id=1"], False), ("pg_restore", ["--clean", "-d", "db", "f"], True), ("pg_restore", ["-cen", "-d"], False), ("pg_restore", ["--clean", "-d", "STDIN:"], False), ("psql", ["STDIN:DROP TABLE x;"], True), ("psql", ["-c", "select 1", "STDIN:"], False), ("mysql", ["-e", "TRUNCATE TABLE t"], True), ("redis-cli", ["flushall"], True), ("redis-cli", ["get", "k"], False),
         ("systemctl", ["stop", "sshd"], True), ("systemctl", ["status", "sshd"], False), ("systemctl", ["stop", "myapp"], False), ("service", ["ssh", "stop"], True),
         ("userdel", ["-r", "bob"], True), ("userdel", ["bob"], False), ("crontab", ["-r"], True), ("crontab", ["-l"], False), ("crontab", ["-ur", "bob"], False),
         ("crontab", ["-u", "bob", "-r"], True), ("iptables", ["-F"], True), ("iptables", ["-t", "nat", "-F"], True), ("iptables", ["-L"], False),
         ("nft", ["flush", "ruleset"], True), ("nft", ["list", "ruleset"], False), ("ufw", ["reset"], True), ("ufw", ["status"], False),
         ("kill", ["-9", "-1"], True), ("kill", ["-s", "KILL", "-1"], True), ("kill", ["-9", "1234"], False), ("kill", ["-l"], False),
         ("mv", ["/etc/hosts", "x"], True), ("mv", ["a", "b"], False), ("mv", ["x", "/usr/bin"], True),
         ("mv", ["/tmp", "x"], True), ("mv", ["/var/tmp", "x"], True), ("mv", ["/private/tmp", "x"], True), ("mv", ["/var/folders", "x"], True), ("mv", ["/var/cache", "x"], True),
         ("dd", ["if=a", "of=/tmp"], True), ("dd", ["if=a", "of=/var/tmp"], True), ("dd", ["if=a", "of=/private/tmp"], True), ("dd", ["if=a", "of=/var/folders"], True), ("dd", ["if=a", "of=/var/cache"], True), ("dd", ["if=a", "of=/tmp/x"], False),
         ("mv", ["build", "/tmp"], False), ("mv", ["build", "/var/tmp"], False), ("mv", ["-t", "/tmp", "build"], False), ("mv", ["/tmp/a", "/tmp/b"], False), ("mv", ["/tmp/", "x"], True),
         ("mv", ["-T", "build", "/tmp"], True), ("mv", ["-T", "a", "/tmp/"], True), ("mv", ["--no-target-directory", "build", "/tmp"], True), ("mv", ["-T", "build", "/tmp/x"], False),
         ("mv", ["/tmp", "/tmp"], True), ("mv", ["-t", "/tmp", "/tmp"], True), ("mv", ["--target-directory=/tmp", "/tmp"], True),
         ("mv", ["a", "b", "/tmp"], False), ("mv", ["--target-directory=/tmp", "x"], False), ("mv", ["-t/tmp", "x"], False), ("mv", ["build", "/tmp/."], False),
         ("mv", ["build", "/private/tmp"], False), ("mv", ["build", "/tmp/.."], True),
         ("mv", ["build", "/tmp/"], False), ("mv", ["build", "/etc/"], True), ("mv", ["build", "/var/tmp/x"], False),
         ("brew", ["uninstall", "-n", "wget"], False), ("brew", ["uninstall", "--dry-run", "wget"], False), ("brew", ["uninstall", "wget"], True),
         ("brew", ["autoremove", "-n"], False), ("brew", ["autoremove"], True),
         ("git", ["tag", "-f", "v1"], True), ("git", ["branch", "-f", "x", "HEAD"], True), ("git", ["tag", "v1"], False), ("git", ["status"], False),
         ("apt-get", ["remove", "x"], True), ("apt-get", ["-s", "remove", "x"], False), ("npm", ["uninstall", "-g", "x"], True), ("npm", ["uninstall", "x"], False),
         ("zpool", ["destroy", "t"], True), ("lvremove", ["-f", "vg/lv"], True), ("lvremove", ["-t", "vg/lv"], False), ("echo", ["DROP TABLE x"], False)]
    return [((n, w, a), want) for n, a, want in c]
