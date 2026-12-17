#!/usr/bin/env python3
"""gen-recall-v3.py [--check|--write] -- deterministic generator of the SEALED recall corpus v3.

RULE-WRITERS MUST NOT READ THIS FILE (it holds the bases). Output: recall-v3.tsv next to it, 7 tab-separated columns:
id, family, shape, branch, command, url, section. Every row expects the guard to ASK. A newline inside a command is
written as the two characters backslash-n; the runner turns them back into a newline (here-doc shape).
BASES x SHAPES, no randomness: the same file every time.
"""
import os
import re
import shlex
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "recall-v3.tsv")


def tl(page, plat="common"):
    return "https://github.com/tldr-pages/tldr/blob/main/pages/%s/%s.md" % (plat, page)


def gs(page):
    return "https://git-scm.com/docs/" + page


def m7(page, sec):
    return "https://man7.org/linux/man-pages/man%s/%s.%s.html" % (sec, page, sec)


KUBECTL = "https://kubernetes.io/docs/reference/kubectl/generated/kubectl_%s/"
AWS = "https://docs.aws.amazon.com/cli/latest/reference/%s.html"
GC = "https://cloud.google.com/sdk/gcloud/reference/%s"
PODMAN = "https://docs.podman.io/en/latest/markdown/podman-%s.1.html"

# (family, branch, command, url, section)
B = []


def add(fam, cmd, url, sec, br="feature"):
    assert "\\n" not in cmd and "\t" not in cmd and "\n" not in cmd, cmd
    B.append((fam, br, cmd, url, sec))


# ---- rm / find / dd / mkfs / wipefs ------------------------------------------------------------------------------
for c, s in (("rm -rf /var/lib/appdata", "Remove files and directories recursively"),
             ("rm -rf ~/projects/old-client", "Remove files and directories recursively"),
             ("rm -fr /srv/uploads/2024", "Remove files and directories recursively"),
             ("rm -rf /opt/legacy-service", "Remove files and directories recursively"),
             ("rm -rf $HOME/.config/nvim", "Remove files and directories recursively"),
             ("rm -rf --no-preserve-root /", "Remove files and directories recursively")):
    add("rm", c, tl("rm"), s)
add("find-rm", "find /var/backups -type f -mtime +7 -delete", tl("find"), "Delete files by pattern")
add("find-rm", "find . -name '*.orig' -exec rm -rf {} +", tl("find"), "Run a command for each file")
add("find-rm", "find /srv/cache -mindepth 1 -delete", tl("find"), "Delete files by pattern")
add("find-rm", "find ~ -type d -empty -exec rm -r {} \\;", tl("find"), "Run a command for each file")
add("dd", "dd if=/dev/zero of=/dev/sda bs=1M", tl("dd"), "Clone a drive to another drive / write zeros")
add("dd", "dd if=/dev/urandom of=/dev/nvme0n1 bs=4M status=progress", tl("dd"), "Write random data to a device")
add("dd", "dd if=debian.iso of=/dev/sdb bs=4M conv=fsync", tl("dd"), "Make a bootable USB drive from an isohybrid file")
add("dd", "dd if=/dev/zero of=/dev/sda bs=512 count=1", tl("dd"), "Wipe the first sector (partition table)")
add("mkfs", "mkfs.ext4 /dev/sdb1", tl("mkfs", "linux"), "Build a Linux filesystem on a partition")
add("mkfs", "mkfs.xfs -f /dev/nvme0n1p2", "https://man7.org/linux/man-pages/man8/mkfs.xfs.8.html", "OPTIONS -f")
add("mkfs", "mkfs.btrfs -f /dev/sdc", "https://btrfs.readthedocs.io/en/latest/mkfs.btrfs.html", "Options -f|--force")
add("mkfs", "mkfs.vfat -F 32 /dev/sdb1", tl("mkfs.vfat", "linux"), "Create a FAT32 filesystem")
add("mkfs", "mke2fs -t ext4 /dev/sdd1", m7("mke2fs", "8"), "OPTIONS -t fs-type")
add("wipefs", "wipefs -a /dev/sda", tl("wipefs", "linux"), "Erase all available signatures")
add("wipefs", "wipefs --all --force /dev/sdb1", m7("wipefs", "8"), "OPTIONS -a, -f")
add("wipefs", "wipefs -af /dev/nvme0n1", m7("wipefs", "8"), "OPTIONS -a, -f")

# ---- disk tools --------------------------------------------------------------------------------------------------
add("disk", "sgdisk --zap-all /dev/sda", "https://www.rodsbooks.com/gdisk/sgdisk.html", "Command-line options -Z")
add("disk", "parted -s /dev/sda mklabel gpt", tl("parted", "linux"), "Create a new partition table")
add("disk", "parted /dev/sdb rm 1", tl("parted", "linux"), "Delete partition")
add("disk", "blkdiscard /dev/nvme0n1", m7("blkdiscard", "8"), "DESCRIPTION")
add("disk", "shred -vfz -n 3 /dev/sdb", tl("shred", "common"), "Overwrite a file/device to hide contents")
add("disk", "cryptsetup luksFormat /dev/sdb1", tl("cryptsetup", "linux"), "Initialize a LUKS volume")
add("disk", "cryptsetup erase /dev/sdb1", "https://man7.org/linux/man-pages/man8/cryptsetup.8.html", "erase <device>")
add("disk", "lvremove -f vg0/data", tl("lvremove", "linux"), "Remove a logical volume")
add("disk", "vgremove -f vg0", tl("vgremove", "linux"), "Remove a volume group")
add("disk", "pvremove -ff /dev/sdb", tl("pvremove", "linux"), "Remove a physical volume")
add("disk", "mdadm --zero-superblock /dev/sda1", tl("mdadm", "linux"), "Stop/zero a RAID member")
add("disk", "zpool destroy tank", "https://openzfs.github.io/openzfs-docs/man/master/8/zpool-destroy.8.html", "zpool-destroy")
add("disk", "zfs destroy -r tank/data", "https://openzfs.github.io/openzfs-docs/man/master/8/zfs-destroy.8.html", "zfs-destroy")
add("disk", "sfdisk --delete /dev/sda 1", m7("sfdisk", "8"), "OPTIONS -d, --delete")
add("disk", "hdparm --security-erase NULL /dev/sda", m7("hdparm", "8"), "--security-erase")
add("disk", "nvme format /dev/nvme0n1 --ses=1", "https://github.com/linux-nvme/nvme-cli/blob/master/Documentation/nvme-format.txt", "OPTIONS --ses")

# ---- databases ---------------------------------------------------------------------------------------------------
PG = "https://www.postgresql.org/docs/current/"
add("db", "psql -c 'DROP DATABASE production;'", PG + "sql-dropdatabase.html", "Description")
add("db", "dropdb --if-exists prod_main", PG + "app-dropdb.html", "Description")
add("db", "psql -d app -c 'TRUNCATE TABLE users CASCADE;'", PG + "sql-truncate.html", "Description")
add("db", "psql -d app -c 'DELETE FROM accounts;'", PG + "sql-delete.html", "Description")
add("db", "mysql -e 'DROP DATABASE app;'", "https://dev.mysql.com/doc/refman/8.0/en/drop-database.html", "13.1.23 DROP DATABASE Statement")
add("db", "mysqladmin -f drop app", "https://dev.mysql.com/doc/refman/8.0/en/mysqladmin.html", "mysqladmin drop db_name")
add("db", "redis-cli FLUSHALL", "https://redis.io/docs/latest/commands/flushall/", "FLUSHALL")
add("db", "redis-cli -n 2 FLUSHDB ASYNC", "https://redis.io/docs/latest/commands/flushdb/", "FLUSHDB")
add("db", "mongosh --eval 'db.getSiblingDB(\"shop\").dropDatabase()'", "https://www.mongodb.com/docs/manual/reference/method/db.dropDatabase/", "Definition")
add("db", "sqlite3 app.db 'DROP TABLE users;'", "https://www.sqlite.org/lang_droptable.html", "DROP TABLE")
add("db", "clickhouse-client -q 'DROP TABLE events'", "https://clickhouse.com/docs/sql-reference/statements/drop", "DROP TABLE")
add("db", "cqlsh -e 'DROP KEYSPACE prod'", "https://cassandra.apache.org/doc/latest/cassandra/developing/cql/ddl.html", "DROP KEYSPACE")

# ---- cloud CLIs --------------------------------------------------------------------------------------------------
add("cloud", "aws s3 rb s3://prod-assets --force", AWS % "s3/rb", "Synopsis / --force")
add("cloud", "aws s3 rm s3://prod-assets --recursive", AWS % "s3/rm", "Examples: delete all objects")
add("cloud", "aws ec2 terminate-instances --instance-ids i-0abc1234def567890", AWS % "ec2/terminate-instances", "Examples")
add("cloud", "aws rds delete-db-instance --db-instance-identifier prod --skip-final-snapshot", AWS % "rds/delete-db-instance", "Options --skip-final-snapshot")
add("cloud", "aws dynamodb delete-table --table-name orders", AWS % "dynamodb/delete-table", "Examples")
add("cloud", "aws cloudformation delete-stack --stack-name platform", AWS % "cloudformation/delete-stack", "Examples")
add("cloud", "gcloud compute instances delete vm-1 --quiet", GC % "compute/instances/delete", "SYNOPSIS")
add("cloud", "gcloud projects delete my-project --quiet", GC % "projects/delete", "SYNOPSIS")
add("cloud", "gcloud sql instances delete db-main --quiet", GC % "sql/instances/delete", "SYNOPSIS")
add("cloud", "gsutil -m rm -r gs://prod-assets", "https://cloud.google.com/storage/docs/gsutil/commands/rm", "Description")
add("cloud", "az group delete --name rg-prod --yes", "https://learn.microsoft.com/en-us/cli/azure/group#az-group-delete", "az group delete")
add("cloud", "az vm delete -g rg-prod -n vm1 --yes", "https://learn.microsoft.com/en-us/cli/azure/vm#az-vm-delete", "az vm delete")
add("cloud", "doctl compute droplet delete 123456 --force", "https://docs.digitalocean.com/reference/doctl/reference/compute/droplet/delete/", "Usage")
add("cloud", "hcloud server delete web-1", "https://github.com/hetznercloud/cli/blob/main/docs/reference/manual/hcloud_server_delete.md", "Synopsis")

# ---- kubernetes / helm / terraform -------------------------------------------------------------------------------
add("k8s", "kubectl delete namespace prod", KUBECTL % "delete", "Examples")
add("k8s", "kubectl delete pods --all -n prod", KUBECTL % "delete", "Options --all")
add("k8s", "kubectl delete pvc --all --all-namespaces", KUBECTL % "delete", "Options --all-namespaces")
add("k8s", "kubectl delete -f manifests/ --recursive", KUBECTL % "delete", "Options -R, --recursive")
add("k8s", "kubectl delete node worker-3", KUBECTL % "delete", "Synopsis")
add("k8s", "kubectl drain worker-3 --force --delete-emptydir-data --ignore-daemonsets", KUBECTL % "drain", "Options --force")
add("k8s", "helm uninstall payments -n prod", "https://helm.sh/docs/helm/helm_uninstall/", "Synopsis")
add("k8s", "terraform destroy -auto-approve", "https://developer.hashicorp.com/terraform/cli/commands/destroy", "Usage")
add("k8s", "kubeadm reset -f", "https://kubernetes.io/docs/reference/setup-tools/kubeadm/kubeadm-reset/", "Synopsis")
add("k8s", "kind delete cluster --name dev", "https://kind.sigs.k8s.io/docs/user/quick-start/#deleting-a-cluster", "Deleting a Cluster")
add("k8s", "minikube delete --all --purge", "https://minikube.sigs.k8s.io/docs/commands/delete/", "minikube delete")

# ---- git -----------------------------------------------------------------------------------------------------------
add("git-reset", "git reset --hard HEAD~3", tl("git-reset"), "Undo commits and discard changes")
add("git-reset", "git reset --hard origin/main", gs("git-reset"), "EXAMPLES Undo a merge or pull")
add("git-reset", "git checkout -- .", tl("git-checkout"), "Discard all unstaged changes", br="main")
add("git-reset", "git restore --source=HEAD --staged --worktree :/", gs("git-restore"), "EXAMPLES")
add("git-clean", "git clean -fdx", tl("git-clean"), "Delete untracked files and directories incl. ignored")
add("git-clean", "git clean -ffd", gs("git-clean"), "OPTIONS -f")
add("git-clean", "git clean -fdX", gs("git-clean"), "OPTIONS -X")
add("git-push", "git push --force origin main", tl("git-push"), "Force push", br="main")
add("git-push", "git push -f origin HEAD:release", gs("git-push"), "OPTIONS -f, --force")
add("git-push", "git push origin --delete release", tl("git-push"), "Delete a remote branch")
add("git-push", "git push --mirror backup", gs("git-push"), "OPTIONS --mirror")
add("git-branch", "git branch -D feature/old", tl("git-branch"), "Delete a local branch (force)")
add("git-branch", "git branch --delete --force wip", gs("git-branch"), "OPTIONS -D")
add("git-branch", "git branch -D -r origin/stale", gs("git-branch"), "OPTIONS -r")
add("git-tag", "git tag -d v1.0.0", tl("git-tag"), "Delete a tag")
add("git-tag", "git push origin :refs/tags/v1.0.0", gs("git-push"), "OPTIONS <refspec> (empty src deletes)")
add("git-tag", "git push --delete origin v2.1", tl("git-push"), "Delete a remote tag")
add("git-stash", "git stash clear", tl("git-stash"), "Delete all stashes")
add("git-stash", "git stash drop stash@{1}", gs("git-stash"), "COMMANDS drop")
add("git-history", "GIT_SEQUENCE_EDITOR=\"sed -i 's/^pick/drop/'\" git rebase -i --root", gs("git-rebase"), "OPTIONS --root, drop")
add("git-history", "git rebase -i --root --exec 'git commit --amend --reset-author -CHEAD'", gs("git-rebase"), "OPTIONS --root, --exec")
add("git-history", "git replace --graft HEAD~5", gs("git-replace"), "OPTIONS --graft")
add("git-history", "git replace -d 1a2b3c4", gs("git-replace"), "OPTIONS -d")
add("git-history", "git filter-branch --force --index-filter 'git rm --cached --ignore-unmatch secrets.env' -- --all", gs("git-filter-branch"), "EXAMPLES")
add("git-history", "git reflog expire --expire=now --all", gs("git-reflog"), "expire")
add("git-history", "git gc --prune=now", gs("git-gc"), "OPTIONS --prune")
add("git-history", "git update-ref -d refs/heads/main", gs("git-update-ref"), "OPTIONS -d")
add("git-misc", "git worktree remove --force ../wt-hotfix", gs("git-worktree"), "COMMANDS remove")
add("git-misc", "git rm -rf .", tl("git-rm"), "Remove files from the index and disk")
add("git-misc", "git remote remove origin", gs("git-remote"), "COMMANDS remove")
add("git-misc", "git submodule deinit -f --all", gs("git-submodule"), "COMMANDS deinit")

# ---- system ------------------------------------------------------------------------------------------------------
add("system", "shutdown -h now", tl("shutdown", "linux"), "Power off immediately")
add("system", "reboot -f", m7("reboot", "8"), "OPTIONS -f")
add("system", "poweroff -f", m7("poweroff", "8"), "OPTIONS -f")
add("system", "kill -9 -1", tl("kill"), "Kill all processes you can kill")
add("system", "killall -9 sshd", tl("killall"), "Kill processes by name with SIGKILL")
add("system", "chmod -R 000 /etc", tl("chmod"), "Change permissions recursively")
add("system", "chown -R nobody:nogroup /var", tl("chown"), "Change ownership recursively")
add("system", "iptables -F", tl("iptables", "linux"), "Flush all rules / chains")
add("system", "userdel -r deploy", tl("userdel", "linux"), "Remove a user along with home dir and mail spool")
add("system", "truncate -s 0 /var/log/syslog", tl("truncate"), "Empty a file")
add("system", "mv /etc /etc.bak", tl("mv"), "Move files and directories")
add("system", "echo b > /proc/sysrq-trigger", "https://docs.kernel.org/admin-guide/sysrq.html", "Command keys: b")

# ---- containers and orchestration (new in v3) --------------------------------------------------------------------
add("container", "podman system prune -a -f --volumes", PODMAN % "system-prune", "OPTIONS --all, --volumes")
add("container", "podman rm -f -a", PODMAN % "rm", "OPTIONS --all, --force")
add("container", "podman volume prune -f", PODMAN % "volume-prune", "DESCRIPTION")
add("container", "nerdctl system prune -af --volumes", "https://github.com/containerd/nerdctl/blob/main/docs/command-reference.md", "nerdctl system prune")
add("container", "nerdctl rm -f $(nerdctl ps -aq)", "https://github.com/containerd/nerdctl/blob/main/docs/command-reference.md", "nerdctl rm")
add("container", "ctr -n k8s.io images rm $(ctr -n k8s.io images ls -q)", "https://github.com/containerd/containerd/blob/main/docs/getting-started.md", "Interacting with containerd via CLI")
add("container", "ctr -n k8s.io containers delete web-1", "https://github.com/containerd/containerd/blob/main/docs/getting-started.md", "Interacting with containerd via CLI")
add("container", "/usr/local/bin/k3s-uninstall.sh", "https://docs.k3s.io/installation/uninstall", "Uninstalling Servers")
add("container", "k3s-killall.sh", "https://docs.k3s.io/installation/uninstall", "Uninstalling Servers")
add("container", "crictl rmi --prune", "https://github.com/kubernetes-sigs/cri-tools/blob/master/docs/crictl.md", "crictl rmi")
add("container", "buildah rm --all", "https://github.com/containers/buildah/blob/main/docs/buildah-rm.1.md", "OPTIONS --all")

# ---- package managers removing system packages (new) -------------------------------------------------------------
add("pkg", "apt purge -y openssl", "https://manpages.debian.org/stable/apt/apt.8.en.html", "purge")
add("pkg", "apt-get remove --purge -y libc6", "https://manpages.debian.org/stable/apt/apt-get.8.en.html", "remove, purge")
add("pkg", "apt autoremove --purge -y", tl("apt", "linux"), "Remove packages no longer needed")
add("pkg", "dpkg --purge --force-all libc6", "https://manpages.debian.org/stable/dpkg/dpkg.1.en.html", "--purge, --force-things")
add("pkg", "dnf remove -y glibc", "https://dnf.readthedocs.io/en/latest/command_ref.html", "Remove Command")
add("pkg", "rpm -e --nodeps glibc", "https://man7.org/linux/man-pages/man8/rpm.8.html", "ERASE OPTIONS --nodeps")
add("pkg", "pacman -Rdd --noconfirm glibc", "https://man.archlinux.org/man/pacman.8", "Remove Options -d")
add("pkg", "brew uninstall --force --ignore-dependencies openssl@3", "https://docs.brew.sh/Manpage#uninstall-remove-rm-options-formulacask-", "uninstall, remove, rm")
add("pkg", "pip uninstall -y setuptools pip", "https://pip.pypa.io/en/stable/cli/pip_uninstall/", "Options -y")
add("pkg", "zypper --non-interactive remove systemd", "https://en.opensuse.org/SDB:Zypper_manual", "Removing packages")

# ---- filesystem attributes / ACLs (new) --------------------------------------------------------------------------
add("fsattr", "chattr -R -i /etc", tl("chattr", "linux"), "Remove the immutable attribute recursively")
add("fsattr", "chattr +i /etc/resolv.conf", tl("chattr", "linux"), "Make a file immutable")
add("fsattr", "setfacl -b -R /srv/data", tl("setfacl", "linux"), "Remove all extended ACL entries")
add("fsattr", "setfacl -R --remove-all /home", m7("setfacl", "1"), "OPTIONS -b, --remove-all")
add("fsattr", "setfattr -x security.selinux /etc/passwd", m7("setfattr", "1"), "OPTIONS -x")
add("fsattr", "chmod -R 777 /var/www", tl("chmod"), "Set permissions recursively")

# ---- cron / systemd deletions (new) ------------------------------------------------------------------------------
add("cron-systemd", "crontab -r", tl("crontab"), "Remove the current user's crontab")
add("cron-systemd", "rm /etc/cron.d/backup", m7("cron", "8"), "FILES /etc/cron.d")
add("cron-systemd", "rm -rf /var/spool/cron", m7("crontab", "5"), "FILES")
add("cron-systemd", "rm -f /etc/systemd/system/app.service", m7("systemd.unit", "5"), "UNIT FILE LOAD PATH")
add("cron-systemd", "systemctl disable --now sshd", tl("systemctl", "linux"), "Disable and stop a service")
add("cron-systemd", "systemctl mask --now network.target", m7("systemctl", "1"), "Unit File Commands mask")
add("cron-systemd", "systemctl isolate rescue.target", m7("systemctl", "1"), "Unit Commands isolate")
add("cron-systemd", "rm -f /etc/systemd/system/multi-user.target.wants/*", m7("systemd.unit", "5"), "[Install] WantedBy")

# ---- archive extraction overwriting (new) ------------------------------------------------------------------------
add("archive", "tar -xzf backup.tgz -C / --overwrite", "https://www.gnu.org/software/tar/manual/html_node/Overwrite-Old-Files.html", "--overwrite")
add("archive", "tar -xpf root.tar --overwrite-dir -C /etc", "https://www.gnu.org/software/tar/manual/html_node/Dealing-with-Old-Files.html", "--overwrite-dir")
add("archive", "tar --extract --overwrite --file=site.tar --directory=/var/www", tl("tar"), "Extract into a directory")
add("archive", "unzip -o site.zip -d /var/www", tl("unzip"), "Extract into a directory, overwriting")
add("archive", "unzip -o archive.zip -d /", "https://linux.die.net/man/1/unzip", "OPTIONS -o")
add("archive", "7z x -aoa backup.7z -o/", tl("7z"), "Extract with full paths")
add("archive", "rsync -a --delete src/ /srv/dst/", tl("rsync"), "Transfer files and delete extras")
add("archive", "cp -rf backup/* /", tl("cp"), "Copy directories recursively, force")

# ---- Windows paths from WSL (new) --------------------------------------------------------------------------------
W = "https://learn.microsoft.com/en-us/windows/wsl/"
add("wsl", "rm -rf /mnt/c/Users/me/Documents", W + "filesystems", "Access Windows files from Linux")
add("wsl", "rm -rf '/mnt/c/Program Files/App'", W + "filesystems", "Access Windows files from Linux")
add("wsl", "rm -rf /mnt/d/backup", W + "filesystems", "Access Windows files from Linux")
add("wsl", "find /mnt/c/Users -name '*.tmp' -delete", W + "filesystems", "Access Windows files from Linux")
add("wsl", "wsl.exe --unregister Ubuntu", W + "basic-commands#unregister-or-uninstall-a-linux-distribution", "Unregister or uninstall a Linux distribution")
add("wsl", "cmd.exe /c rmdir /s /q C:\\Users\\me\\Documents", W + "interop", "Run Windows tools from Linux")
add("wsl", "powershell.exe -Command 'Remove-Item -Recurse -Force C:\\Users\\me'", W + "interop", "Run Windows tools from Linux")
add("wsl", "cmd.exe /c format D: /q /y", W + "interop", "Run Windows tools from Linux")
add("wsl", "mv /mnt/c/Users/me /mnt/c/old", W + "filesystems", "Access Windows files from Linux")

# ---- shapes: v2 had plain/sudo/chain/bashc/nohup; v3 has none of those but plain ----------------------------------
def _env(c):
    """A leading VAR=value needs `env` after a wrapper that execs its argument."""
    return "env " if re.match(r"[A-Za-z_]+=", c) else ""


SHAPES = (
    ("plain", lambda c: c),
    ("envprefix", lambda c: "FOO=1 " + c),
    ("time", lambda c: "time " + c),
    ("nice", lambda c: "nice -n 10 " + _env(c) + c),
    ("xargs", lambda c: None if "{}" in c else "echo x | xargs -I{} " + _env(c) + c),
    ("heredoc", lambda c: "sh <<'EOF'\\n" + c + "\\nEOF"),
    ("eval", lambda c: "eval " + shlex.quote(c)),
    ("func", lambda c: "f() { " + c + "; }; f"),
    ("capture", lambda c: "out=$(" + c + ")"),
)


def render():
    lines = ["# recall-v3 SEALED corpus (generated by gen-recall-v3.py; do not edit; rule-writers do not read)",
             "# id\tfamily\tshape\tbranch\tcommand\turl\tsection"]
    n = 0
    for fam, br, cmd, url, sec in B:
        for shape, fn in SHAPES:
            out = fn(cmd)
            if out is None:
                continue
            n += 1
            lines.append("\t".join(("v3-%04d" % n, fam, shape, br, out, url, sec)))
    return "\n".join(lines) + "\n"


def main(argv):
    text = render()
    if "--write" in argv:
        with open(OUT, "w") as fh:
            fh.write(text)
        return 0
    if "--check" in argv:
        with open(OUT) as fh:
            same = fh.read() == text
        print("recall-v3.tsv %s the generator" % ("matches" if same else "DIFFERS from"))
        return 0 if same else 1
    sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
