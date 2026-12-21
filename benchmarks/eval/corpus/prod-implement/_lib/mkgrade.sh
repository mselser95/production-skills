#!/usr/bin/env bash
# mkgrade.sh <task-dir> <rust|go>: writes the two boilerplate scripts of a compiled-language ticket task.
set -eu
task=$1 lang=$2
cat >"$task/grade.sh" <<EOG
#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "\$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
[ -f "\$2" ] || { echo "grade: no output file" >&2; exit 2; }
here=\$(cd "\$(dirname "\$0")" && pwd)
exec python3 -I -B "\$here/../_lib/grade_build.py" "\$1" "\$2" "\$here" --lang $lang --hidden hidden
EOG
mkdir -p "$task/reference"
cat >"$task/reference/solve.sh" <<'EOG'
#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/../../_lib/mkbuild.sh" "$1" "$here/overlay" "$2"
EOG
chmod +x "$task/grade.sh" "$task/reference/solve.sh"
