#!/usr/bin/env bash
# sa-probe.sh - the live lane's proof that sa is disabled: one login attempt as sa through the wrapper (a caller allowed to opt in to sa; it must stay the PARENT of sql.sh, so no exec).
bash /bootstrap/sql.sh --allow-sa sa -h -1 -Q "SET NOCOUNT ON; SELECT 1"
