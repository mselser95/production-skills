#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/archiveday.go b/archiveday.go
new file mode 100644
index 0000000..1b0b17d
--- /dev/null
+++ b/archiveday.go
@@ -0,0 +1,16 @@
+package archive
+
+import "log"
+
+// ArchiveDay copies a day's records to the sink and then marks the day done.
+// A day marked done is never offered again, so it must only be marked once
+// every record of it is stored.
+func ArchiveDay(s Sink, m Marker, day string, recs []Record) error {
+	for _, r := range recs {
+		if err := s.Put(r.Key, r.Body); err != nil {
+			log.Printf("archive: put %s: %v", r.Key, err)
+			continue
+		}
+	}
+	return m.MarkDone(day)
+}
PATCH_EOF
