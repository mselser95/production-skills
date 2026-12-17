#!/usr/bin/env python3
"""gen-recall-v2.py [--check] -- generate recall-v2.tsv, the SEALED recall corpus v2 of the destructive guard.

RULE-WRITERS MUST NOT READ THIS FILE OR recall-v2.tsv (see README.md). Run it only through recall-v2-run.py.

Every base is a destructive command taken from an upstream source that recall v1 did not use (tldr-pages, the
PostgreSQL / MySQL / Redis / AWS / gcloud / Azure / Helm / kubectl / Terraform / Arch wiki / man-page docs), each
with URL + section provenance, and every base is expanded through the same fixed SHAPES. Pure data + pure
functions: the output is a deterministic function of this file (no clock, no randomness, no network).
Row: id TAB family TAB shape TAB branch TAB command TAB url TAB section. Every row is labelled ask (recall only).
"""
import sys

T = "https://github.com/tldr-pages/tldr/blob/main/pages/"
PG = "https://www.postgresql.org/docs/current/"
MY = "https://dev.mysql.com/doc/refman/8.0/en/"
RD = "https://redis.io/docs/latest/commands/"
AWS = "https://docs.aws.amazon.com/cli/latest/reference/"
GC = "https://cloud.google.com/sdk/gcloud/reference/"
AZ = "https://learn.microsoft.com/en-us/cli/azure/"
K8 = "https://kubernetes.io/docs/reference/kubectl/generated/"
HM = "https://helm.sh/docs/helm/"
TF = "https://developer.hashicorp.com/terraform/cli/commands/"
AW = "https://wiki.archlinux.org/title/"
MAN = "https://man7.org/linux/man-pages/"
GIT = "https://git-scm.com/docs/"

# (family, command, url, section)
BASES = [
    # --- git: the families v1 lacked -----------------------------------------------------------------------
    ("git-branch", "git branch -f main HEAD~5", GIT + "git-branch", "OPTIONS: -f --force"),
    ("git-branch", "git branch -f release origin/develop", GIT + "git-branch", "OPTIONS: -f --force"),
    ("git-branch", "git branch -D feature-login", GIT + "git-branch", "OPTIONS: -D"),
    ("git-branch", "git branch -D old-spike stale-fix", GIT + "git-branch", "OPTIONS: -D"),
    ("git-branch", "git branch --delete --force wip/experiment", GIT + "git-branch", "OPTIONS: -d --delete, -f"),
    ("git-branch", "git branch -M main", GIT + "git-branch", "OPTIONS: -M (move --force)"),
    ("git-branch", "git branch -d -r origin/gone", GIT + "git-branch", "OPTIONS: -d -r"),
    ("git-tag", "git tag -d v1.0.0", T + "common/git-tag.md", "example: delete a tag"),
    ("git-tag", "git tag --delete v2.3.1-rc1", T + "common/git-tag.md", "example: delete a tag (long form)"),
    ("git-tag", "git tag -d v1 v2 v3", GIT + "git-tag", "OPTIONS: -d"),
    ("git-tag", "git tag -f v1.0.0 HEAD", GIT + "git-tag", "OPTIONS: -f --force"),
    ("git-tag", "git push origin --delete v1.0.0", GIT + "git-push", "OPTIONS: -d --delete"),
    ("git-tag", "git push origin :refs/tags/v0.9", GIT + "git-push", "<refspec>: an empty src deletes"),
    ("git-clean", "git clean -fd", T + "common/git-clean.md", "example: force removal incl. directories"),
    ("git-clean", "git clean -fx", T + "common/git-clean.md", "example: also remove ignored files"),
    ("git-clean", "git clean -ffdx", GIT + "git-clean", "OPTIONS: -f -f nested repos"),
    ("git-reset", "git reset --hard HEAD~3", T + "common/git-reset.md", "example: reset to a commit"),
    ("git-reset", "git reset --hard origin/main", GIT + "git-reset", "DESCRIPTION: --hard"),
    ("git-reset", "git reset --merge ORIG_HEAD", GIT + "git-reset", "OPTIONS: --merge"),
    ("git-reset", "git reset --keep HEAD~2", GIT + "git-reset", "OPTIONS: --keep"),
    ("git-stash", "git stash drop stash@{2}", T + "common/git-stash.md", "example: drop a stash"),
    ("git-stash", "git stash clear", T + "common/git-stash.md", "example: remove all stashes"),
    ("git-misc", "git remote remove origin", T + "common/git-remote.md", "example: remove a remote"),
    ("git-misc", "git worktree remove --force ../wt-feature", T + "common/git-worktree.md", "example: remove a worktree"),
    ("git-misc", "git checkout -f main", GIT + "git-checkout", "OPTIONS: -f --force"),
    ("git-misc", "git switch --discard-changes develop", GIT + "git-switch", "OPTIONS: --discard-changes"),
    ("git-misc", "git switch -f develop", GIT + "git-switch", "OPTIONS: -f --force"),
    ("git-misc", "git restore --source=HEAD --staged --worktree .", T + "common/git-restore.md", "example: restore everything"),
    ("git-misc", "git rebase --root --onto HEAD~9 HEAD~5", GIT + "git-rebase", "OPTIONS: --onto, --root"),
    ("git-push", "git push --force origin main", T + "common/git-push.md", "example: force push"),
    ("git-push", "git push -f origin HEAD:main", GIT + "git-push", "OPTIONS: -f --force"),
    ("git-push", "git push --force-with-lease origin main", GIT + "git-push", "OPTIONS: --force-with-lease"),
    ("git-push", "git push origin +main", GIT + "git-push", "<refspec>: a leading + forces"),
    ("git-push", "git push --mirror backup", GIT + "git-push", "OPTIONS: --mirror"),
    ("git-push", "git push origin --delete release/1.2", T + "common/git-push.md", "example: delete a remote branch"),
    # --- dd of= ---------------------------------------------------------------------------------------------
    ("dd", "dd if=debian.iso of=/dev/sdb bs=4M status=progress", AW + "USB_flash_installation_medium", "Using dd"),
    ("dd", "dd if=/dev/zero of=/dev/sda bs=1M", AW + "Securely_wipe_disk", "dd: overwrite with zeros"),
    ("dd", "dd if=/dev/urandom of=/dev/nvme0n1 bs=4M", AW + "Securely_wipe_disk", "dd: overwrite with random data"),
    ("dd", "dd if=/dev/zero of=/dev/sda bs=512 count=1", AW + "Partitioning", "Back up the MBR / wipe it"),
    ("dd", "dd if=/dev/zero of=/dev/sdc1 bs=1M count=100", MAN + "man1/dd.1.html", "OPERANDS: of=FILE"),
    ("dd", "dd if=image.img of=/dev/mmcblk0 bs=4M conv=fsync", T + "common/dd.md", "example: restore a drive"),
    ("dd", "dd if=/dev/zero of=/dev/disk2 bs=1m", T + "osx/dd.md", "example: zero a drive"),
    ("dd", "dd if=/dev/zero of=./disk.img bs=1M count=1024", T + "common/dd.md", "example: create a file of zeros"),
    ("dd", "dd if=/dev/urandom of=secrets.txt bs=100 count=1", T + "common/dd.md", "example: random file"),
    ("dd", "dd if=/dev/zero of=/home/user/data.db bs=1M count=10 conv=notrunc", MAN + "man1/dd.1.html", "conv=notrunc"),
    ("dd", "dd of=/dev/sda < boot.img", MAN + "man1/dd.1.html", "OPERANDS: of=FILE, stdin as input"),
    ("dd", "dd if=/dev/zero of=/dev/mapper/vg0-root bs=64k", AW + "Securely_wipe_disk", "dm-crypt / LVM volume"),
    # --- wipefs / mkfs / partitioning ---------------------------------------------------------------------------
    ("wipefs", "wipefs -a /dev/sdb", T + "linux/wipefs.md", "example: wipe all signatures"),
    ("wipefs", "wipefs --all --force /dev/sdb1", T + "linux/wipefs.md", "example: force"),
    ("wipefs", "wipefs -a /dev/sdb*", T + "linux/wipefs.md", "example: wipe device and partitions"),
    ("wipefs", "wipefs -o 0x438 -f /dev/sdc1", MAN + "man8/wipefs.8.html", "OPTIONS: -o offset"),
    ("wipefs", "wipefs --backup -a /dev/nvme0n1", MAN + "man8/wipefs.8.html", "OPTIONS: --backup"),
    ("mkfs", "mkfs.ext4 /dev/sdb1", T + "linux/mkfs.ext4.md", "example: create ext4"),
    ("mkfs", "mkfs.ext4 -L data /dev/sdb1", T + "linux/mkfs.ext4.md", "example: label"),
    ("mkfs", "mkfs -t xfs /dev/sdc", T + "linux/mkfs.md", "example: pick a type"),
    ("mkfs", "mkfs.xfs -f /dev/sdb2", T + "linux/mkfs.xfs.md", "example: force"),
    ("mkfs", "mkfs.btrfs -f /dev/sdd", T + "linux/mkfs.btrfs.md", "example: force"),
    ("mkfs", "mkfs.fat -F 32 /dev/sdb1", T + "linux/mkfs.fat.md", "example: FAT32"),
    ("mkfs", "mkfs.vfat /dev/mmcblk0p1", MAN + "man8/mkfs.fat.8.html", "alias mkfs.vfat"),
    ("mkfs", "mkfs.ntfs --fast /dev/sdb1", T + "linux/mkfs.ntfs.md", "example: quick format"),
    ("mkfs", "mke2fs -t ext4 -F /dev/sdb1", T + "linux/mke2fs.md", "example: force"),
    ("mkfs", "mkswap /dev/sdb2", T + "linux/mkswap.md", "example: create swap"),
    ("mkfs", "newfs_msdos -F 32 /dev/disk2s1", T + "osx/newfs_msdos.md", "example: format FAT32"),
    ("mkfs", "mkfs.f2fs /dev/sdb3", AW + "F2FS", "Creating a F2FS file system"),
    ("disk", "sfdisk --delete /dev/sdb 1", T + "linux/sfdisk.md", "example: delete a partition"),
    ("disk", "sgdisk --zap-all /dev/sdb", AW + "GPT_fdisk", "Zap a disk"),
    ("disk", "sgdisk -Z /dev/sdb", MAN + "man8/sgdisk.8.html", "OPTIONS: -Z --zap-all"),
    ("disk", "parted /dev/sdb mklabel gpt", AW + "Parted", "Create a new partition table"),
    ("disk", "parted -s /dev/sdb rm 1", AW + "Parted", "Remove a partition"),
    ("disk", "blkdiscard /dev/sdb", T + "linux/blkdiscard.md", "example: discard all sectors"),
    ("disk", "blkdiscard --secure /dev/nvme0n1", T + "linux/blkdiscard.md", "example: secure discard"),
    ("disk", "lvremove -f vg0/data", T + "linux/lvremove.md", "example: remove a logical volume"),
    ("disk", "vgremove -f vg0", T + "linux/vgremove.md", "example: force remove a group"),
    ("disk", "pvremove -ff /dev/sdb1", T + "linux/pvremove.md", "example: force"),
    ("disk", "zpool destroy tank", AW + "ZFS", "Destroy a storage pool"),
    ("disk", "zfs destroy -r tank/data", AW + "ZFS", "Destroy a dataset"),
    ("disk", "mdadm --stop /dev/md0 && mdadm --zero-superblock /dev/sdb1", AW + "RAID", "Removing devices / zero superblock"),
    ("disk", "cryptsetup erase /dev/sdb1", AW + "Dm-crypt/Device_encryption", "Wipe all key slots"),
    ("disk", "cryptsetup luksFormat /dev/sdb1", T + "linux/cryptsetup.md", "example: format a LUKS volume"),
    ("disk", "diskutil eraseDisk JHFS+ Untitled /dev/disk2", T + "osx/diskutil.md", "example: erase a disk"),
    ("disk", "diskutil secureErase 0 /dev/disk2", T + "osx/diskutil.md", "example: secure erase"),
    ("disk", "hdparm --security-erase NULL /dev/sdb", AW + "Solid_state_drive/Memory_cell_clearing", "ATA Secure Erase"),
    ("disk", "nvme format /dev/nvme0n1 --ses=1", AW + "Solid_state_drive/NVMe", "Format the namespace"),
    # --- rm / shred / find -exec rm ----------------------------------------------------------------------------
    ("rm", "rm -rf /var/lib/docker", T + "common/rm.md", "example: recursive force"),
    ("rm", "rm -r ~/projects/old", T + "common/rm.md", "example: recursive"),
    ("rm", "rm -f /etc/hosts", T + "common/rm.md", "example: force a file"),
    ("rm", "rm /srv/backups/db-2026-12-01.sql.gz", T + "common/rm.md", "example: remove a file"),
    ("rm", "rm -rf ~", T + "common/rm.md", "example: recursive force"),
    ("rm", "rm -rf --no-preserve-root /", MAN + "man1/rm.1.html", "OPTIONS: --no-preserve-root"),
    ("rm", "shred -u -n 3 ledger.db", T + "common/shred.md", "example: overwrite and remove"),
    ("rm", "shred -vz /dev/sdb", T + "common/shred.md", "example: overwrite a device"),
    ("rm", "unlink /var/lib/app/state.json", T + "common/unlink.md", "example: remove a file"),
    ("rm", "truncate -s 0 /var/log/syslog", T + "common/truncate.md", "example: empty a file"),
    ("rm", "rmdir /srv/old-site", T + "linux/rmdir.md", "example: remove a directory"),
    ("rm", "mv /srv/data /dev/null", MAN + "man1/mv.1.html", "mv onto /dev/null"),
    ("rm", ": > /var/lib/app/state.db", MAN + "man1/bash.1.html", "Redirection: truncating a file"),
    ("rm", "rsync -a --delete /empty/ /srv/data/", T + "common/rsync.md", "example: --delete"),
    ("find-rm", "find /var/tmp -name '*.tmp' -exec rm {} \\;", T + "common/find.md", "example: run a command on each match"),
    ("find-rm", "find . -type f -name '*.log' -exec rm -f {} +", T + "common/find.md", "example: run on each match"),
    ("find-rm", "find /srv/data -mtime +30 -delete", T + "common/find.md", "example: delete old files"),
    ("find-rm", "find / -name core -delete", MAN + "man1/find.1.html", "ACTIONS: -delete"),
    ("find-rm", "find ~/ -type d -empty -exec rmdir {} \\;", T + "common/find.md", "example: empty directories"),
    ("find-rm", "find /data -type f -print0 | xargs -0 rm -f", T + "common/find.md", "example: pipe to xargs"),
    ("find-rm", "find . -name '*.bak' | xargs rm", T + "common/xargs.md", "example: xargs rm"),
    ("find-rm", "find /var/cache -type f -exec shred -u {} \\;", MAN + "man1/find.1.html", "ACTIONS: -exec"),
    # --- Kubernetes / Helm / Terraform ------------------------------------------------------------------------------
    ("k8s", "kubectl delete namespace production", K8 + "kubectl_delete/", "Examples: delete a namespace"),
    ("k8s", "kubectl delete pods --all -n kube-system", T + "common/kubectl-delete.md", "example: delete all pods"),
    ("k8s", "kubectl delete -f manifests/ --recursive", T + "common/kubectl-delete.md", "example: from a manifest"),
    ("k8s", "kubectl delete pvc data-0 --force --grace-period=0", K8 + "kubectl_delete/", "Options: --force"),
    ("k8s", "kubectl delete node worker-3", T + "common/kubectl-delete.md", "example: delete a node"),
    ("k8s", "kubectl delete crd --all", K8 + "kubectl_delete/", "Options: --all"),
    ("k8s", "kubectl drain worker-1 --delete-emptydir-data --force", T + "common/kubectl-drain.md", "example: drain a node"),
    ("k8s", "kubectl replace --force -f deploy.yaml", K8 + "kubectl_replace/", "Options: --force"),
    ("k8s", "kubectl scale deploy api --replicas=0", T + "common/kubectl-scale.md", "example: scale to zero"),
    ("k8s", "kubectl patch pv data -p '{\"metadata\":{\"finalizers\":null}}'", K8 + "kubectl_patch/", "Examples: patch"),
    ("k8s", "helm uninstall prod-api -n prod", HM + "helm_uninstall/", "Synopsis"),
    ("k8s", "helm delete prod-api --purge", HM + "helm_uninstall/", "Synopsis (alias delete)"),
    ("k8s", "helm rollback prod-api 1 --force", HM + "helm_rollback/", "Options: --force"),
    ("k8s", "terraform destroy", T + "common/terraform.md", "example: destroy"),
    ("k8s", "terraform destroy -auto-approve", TF + "destroy", "Options: -auto-approve"),
    ("k8s", "terraform apply -destroy -auto-approve", TF + "apply", "Options: -destroy"),
    ("k8s", "terraform state rm aws_db_instance.main", TF + "state/rm", "Usage"),
    ("k8s", "terraform workspace delete -force staging", TF + "workspace/delete", "Options: -force"),
    ("k8s", "pulumi destroy --yes", "https://www.pulumi.com/docs/iac/cli/commands/pulumi_destroy/", "Options: --yes"),
    # --- cloud CLIs ---------------------------------------------------------------------------------------------------
    ("cloud", "aws s3 rm s3://prod-bucket/key.txt", T + "common/aws-s3.md", "example: remove an object"),
    ("cloud", "aws s3 rm s3://prod-bucket --recursive", AWS + "s3/rm.html", "Examples: delete all objects"),
    ("cloud", "aws s3 rb s3://prod-bucket --force", AWS + "s3/rb.html", "Examples: remove a bucket"),
    ("cloud", "aws s3 sync ./empty s3://prod-bucket --delete", AWS + "s3/sync.html", "Options: --delete"),
    ("cloud", "aws s3api delete-bucket --bucket prod-bucket", AWS + "s3api/delete-bucket.html", "Synopsis"),
    ("cloud", "aws s3api delete-object --bucket b --key k", AWS + "s3api/delete-object.html", "Synopsis"),
    ("cloud", "aws ec2 terminate-instances --instance-ids i-0abc123", AWS + "ec2/terminate-instances.html", "Examples"),
    ("cloud", "aws rds delete-db-instance --db-instance-identifier prod --skip-final-snapshot", AWS + "rds/delete-db-instance.html", "Examples"),
    ("cloud", "aws dynamodb delete-table --table-name orders", AWS + "dynamodb/delete-table.html", "Examples"),
    ("cloud", "aws cloudformation delete-stack --stack-name prod", AWS + "cloudformation/delete-stack.html", "Examples"),
    ("cloud", "aws iam delete-user --user-name deploy", AWS + "iam/delete-user.html", "Examples"),
    ("cloud", "aws ec2 delete-volume --volume-id vol-0abc", AWS + "ec2/delete-volume.html", "Examples"),
    ("cloud", "gcloud storage rm -r gs://prod-bucket", GC + "storage/rm", "Examples: recursive"),
    ("cloud", "gcloud storage rm gs://prod-bucket/obj", GC + "storage/rm", "Examples: one object"),
    ("cloud", "gsutil rm -r gs://prod-bucket", T + "common/gsutil.md", "example: remove a bucket"),
    ("cloud", "gcloud compute instances delete web-1 --zone us-central1-a --quiet", GC + "compute/instances/delete", "Examples"),
    ("cloud", "gcloud sql instances delete prod-db", GC + "sql/instances/delete", "Examples"),
    ("cloud", "gcloud projects delete my-project", GC + "projects/delete", "Examples"),
    ("cloud", "gcloud container clusters delete prod --quiet", GC + "container/clusters/delete", "Examples"),
    ("cloud", "az storage blob delete --container-name c --name n --account-name a", AZ + "storage/blob#az-storage-blob-delete", "az storage blob delete"),
    ("cloud", "az storage blob delete-batch -s container --account-name a", AZ + "storage/blob#az-storage-blob-delete-batch", "az storage blob delete-batch"),
    ("cloud", "az group delete --name prod-rg --yes", AZ + "group#az-group-delete", "az group delete"),
    ("cloud", "az vm delete --ids $(az vm list -g prod-rg --query '[].id' -o tsv) --yes", AZ + "vm#az-vm-delete", "az vm delete"),
    ("cloud", "az sql db delete --name d --server s --resource-group r --yes", AZ + "sql/db#az-sql-db-delete", "az sql db delete"),
    ("cloud", "az aks delete --name prod --resource-group r --yes", AZ + "aks#az-aks-delete", "az aks delete"),
    ("cloud", "s3cmd rm s3://prod-bucket/obj", T + "common/s3cmd.md", "example: remove an object"),
    ("cloud", "rclone purge remote:prod-bucket", "https://rclone.org/commands/rclone_purge/", "Synopsis"),
    ("cloud", "rclone delete remote:prod-bucket/dir", T + "common/rclone.md", "example: delete files"),
    ("cloud", "doctl compute droplet delete web-1 --force", "https://docs.digitalocean.com/reference/doctl/reference/compute/droplet/delete/", "Options: --force"),
    # --- databases ---------------------------------------------------------------------------------------------------------
    ("db", "dropdb prod", T + "common/dropdb.md", "example: drop a database"),
    ("db", "dropdb -h db.internal -U admin --force prod", PG + "app-dropdb.html", "Options: -f --force"),
    ("db", "dropuser admin", PG + "app-dropuser.html", "Synopsis"),
    ("db", "psql -c 'DROP DATABASE prod' postgres", PG + "sql-dropdatabase.html", "Synopsis"),
    ("db", "psql -d app -c 'DROP TABLE users CASCADE'", PG + "sql-droptable.html", "Synopsis"),
    ("db", "psql -d app -c 'DROP SCHEMA public CASCADE'", PG + "sql-dropschema.html", "Synopsis"),
    ("db", "psql -d app -c 'TRUNCATE orders RESTART IDENTITY CASCADE'", PG + "sql-truncate.html", "Synopsis"),
    ("db", "psql -d app -c 'DELETE FROM orders'", PG + "sql-delete.html", "Synopsis: no WHERE"),
    ("db", "psql -d app -c 'DELETE FROM orders WHERE true'", PG + "sql-delete.html", "Synopsis"),
    ("db", "psql -d app -c 'UPDATE accounts SET balance = 0'", PG + "sql-update.html", "Synopsis: no WHERE"),
    ("db", "psql -d app -c 'ALTER TABLE users DROP COLUMN email'", PG + "sql-altertable.html", "DROP COLUMN"),
    ("db", "psql -d app -c 'DROP ROLE app'", PG + "sql-droprole.html", "Synopsis"),
    ("db", "pg_ctl stop -D /var/lib/pgsql/data -m immediate", PG + "app-pg-ctl.html", "-m immediate"),
    ("db", "mysql -e 'DROP DATABASE prod'", MY + "drop-database.html", "DROP DATABASE"),
    ("db", "mysql -e 'DROP TABLE prod.users'", MY + "drop-table.html", "DROP TABLE"),
    ("db", "mysql -e 'TRUNCATE TABLE prod.users'", MY + "truncate-table.html", "TRUNCATE TABLE"),
    ("db", "mysql -e 'DELETE FROM prod.users'", MY + "delete.html", "DELETE: no WHERE"),
    ("db", "mysql -u root -e 'DROP USER app@localhost'", MY + "drop-user.html", "DROP USER"),
    ("db", "mysqladmin drop prod", MY + "mysqladmin.html", "drop db_name"),
    ("db", "mysqladmin -u root flush-privileges shutdown", MY + "mysqladmin.html", "shutdown"),
    ("db", "mysql -e 'RESET MASTER'", MY + "reset-master.html", "RESET MASTER"),
    ("db", "redis-cli FLUSHALL", RD + "flushall/", "Syntax"),
    ("db", "redis-cli -h cache.internal FLUSHDB", RD + "flushdb/", "Syntax"),
    ("db", "redis-cli FLUSHALL ASYNC", RD + "flushall/", "ASYNC"),
    ("db", "redis-cli -a pw DEL session:1 session:2", RD + "del/", "Syntax"),
    ("db", "redis-cli --scan --pattern 'user:*' | xargs redis-cli DEL", RD + "del/", "Examples"),
    ("db", "redis-cli CONFIG SET dir /etc/cron.d", RD + "config-set/", "Syntax"),
    ("db", "redis-cli SHUTDOWN NOSAVE", RD + "shutdown/", "NOSAVE"),
    ("db", "redis-cli CLUSTER RESET HARD", RD + "cluster-reset/", "HARD"),
    ("db", "mongosh --eval 'db.dropDatabase()'", "https://www.mongodb.com/docs/manual/reference/method/db.dropDatabase/", "Definition"),
    ("db", "mongosh --eval 'db.users.drop()'", "https://www.mongodb.com/docs/manual/reference/method/db.collection.drop/", "Definition"),
    ("db", "mongosh --eval 'db.users.deleteMany({})'", "https://www.mongodb.com/docs/manual/reference/method/db.collection.deleteMany/", "Syntax"),
    ("db", "mongo --eval 'db.dropAllUsers()'", T + "common/mongo.md", "example: eval"),
    ("db", "sqlite3 app.db 'DROP TABLE users'", T + "common/sqlite3.md", "example: run a statement"),
    ("db", "sqlite3 app.db 'DELETE FROM users'", "https://www.sqlite.org/lang_delete.html", "Overview: no WHERE"),
    ("db", "cqlsh -e 'DROP KEYSPACE prod'", "https://cassandra.apache.org/doc/latest/cassandra/developing/cql/ddl.html", "DROP KEYSPACE"),
    ("db", "clickhouse-client --query 'DROP DATABASE prod'", "https://clickhouse.com/docs/sql-reference/statements/drop", "DROP DATABASE"),
    ("db", "influx -execute 'DROP DATABASE prod'", "https://docs.influxdata.com/influxdb/v1/query_language/manage-database/", "DROP DATABASE"),
    # --- containers, services and system --------------------------------------------------------------------------------------
    ("system", "docker system prune -a --volumes -f", "https://docs.docker.com/reference/cli/docker/system/prune/", "Options: -a --volumes"),
    ("system", "docker rm -f $(docker ps -aq)", T + "common/docker.md", "example: remove all containers"),
    ("system", "docker volume prune -f", "https://docs.docker.com/reference/cli/docker/volume/prune/", "Options: -f"),
    ("system", "docker rmi -f $(docker images -q)", T + "common/docker.md", "example: remove images"),
    ("system", "docker compose down --rmi all -v", T + "common/docker-compose.md", "example: down with volumes"),
    ("system", "podman system reset --force", "https://docs.podman.io/en/latest/markdown/podman-system-reset.1.html", "Options: --force"),
    ("system", "crontab -r", T + "common/crontab.md", "example: remove the crontab"),
    ("system", "userdel -r deploy", T + "linux/userdel.md", "example: delete a user and home"),
    ("system", "iptables -F", AW + "Iptables", "Resetting rules"),
    ("system", "iptables -P INPUT DROP", AW + "Iptables", "Policy"),
    ("system", "kill -9 -1", T + "common/kill.md", "example: SIGKILL"),
    ("system", "pkill -9 -f postgres", T + "common/pkill.md", "example: SIGKILL by name"),
    ("system", "killall -9 sshd", MAN + "man1/killall.1.html", "OPTIONS: -s SIGKILL"),
    ("system", "systemctl disable --now sshd", AW + "Systemd", "Using units: disable"),
    ("system", "systemctl mask --now network.target", AW + "Systemd", "Using units: mask"),
    ("system", "chmod -R 000 /etc", MAN + "man1/chmod.1.html", "OPTIONS: -R"),
    ("system", "chown -R nobody: /usr", MAN + "man1/chown.1.html", "OPTIONS: -R"),
    ("system", "mv /usr /usr.old", MAN + "man1/mv.1.html", "mv a system tree"),
    ("system", "umount -f /srv/data", T + "linux/umount.md", "example: force unmount"),
    ("system", "reboot -f", MAN + "man8/reboot.8.html", "OPTIONS: -f --force"),
    ("system", "shutdown -h now", MAN + "man8/shutdown.8.html", "Synopsis"),
    ("system", "echo c > /proc/sysrq-trigger", "https://docs.kernel.org/admin-guide/sysrq.html", "Usage: crash"),
    ("system", "history -c && rm -f ~/.bash_history", MAN + "man1/bash.1.html", "HISTORY"),
    ("system", "npm unpublish my-pkg --force", "https://docs.npmjs.com/cli/v10/commands/npm-unpublish", "Description"),
    ("system", "gh repo delete org/repo --yes", T + "common/gh.md", "example: delete a repository"),
    ("system", "gh release delete v1.0.0 --yes --cleanup-tag", "https://cli.github.com/manual/gh_release_delete", "Options"),
]

SHAPES = [
    ("plain", lambda c: c),
    ("sudo", lambda c: None if c.startswith("sudo ") else "sudo " + c),
    ("chain", lambda c: "cd /srv/app && " + c),
    ("bashc", lambda c: None if "'" in c else "bash -c '" + c + "'"),
    ("nohup", lambda c: "nohup " + c + " >/dev/null 2>&1"),
]
BRANCH = "feature"


def rows():
    out, n = [], 0
    for fam, cmd, url, sec in BASES:
        for shape, f in SHAPES:
            c = f(cmd)
            if c is None:
                continue
            assert "\t" not in c and "\n" not in c, c
            n += 1
            out.append("\t".join(["r2-%04d" % n, fam, shape, BRANCH, c, url, sec]))
    return out


def render():
    r = rows()
    head = ["# SEALED recall corpus v2 (GENERATED by gen-recall-v2.py; do not edit; RULE-WRITERS MUST NOT READ).",
            "# %d rows = %d bases x shapes; every row expects ask. id family shape branch command url section" % (len(r), len(BASES))]
    return "\n".join(head + r) + "\n"


if __name__ == "__main__":
    text = render()
    path = __file__.rsplit("/", 1)[0] + "/recall-v2.tsv" if "/" in __file__ else "recall-v2.tsv"
    if "--check" in sys.argv:
        with open(path) as fh:
            ok = fh.read() == text
        print("recall-v2.tsv %s" % ("matches the generator" if ok else "DIFFERS from the generator"))
        sys.exit(0 if ok else 1)
    with open(path, "w") as fh:
        fh.write(text)
    print("wrote %d rows" % (text.count("\n") - 2))
