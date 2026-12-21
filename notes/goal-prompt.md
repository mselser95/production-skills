production-skills (mselser95/production-skills, ~/dev/personal/production-skills). Estado y detalle: STATE.md y notes/ del worktree .wt/goal (branch goal/state). Leelo cada turno, retomá lo abierto y anotá al cerrar.

HECHO (no rehacer): monorepo-root; web-react (app, api-client, format); design-system (tokens, theme, ui con 12 componentes, gallery); tier de Playwright; servicios Go, Rust y Python; db Postgres 18 + Timescale nacida con métricas; harness de eval (fase 0, legs en CI); gates de peso (fase 3); CI sharded (~189 s) con caché de Go; plan-dag.py e integration-train.py en master.

EN CURSO:
- Tanda 1 (stack/b1: run-once LINT_*, probe-wiring con líneas partidas, weights --merge) espera el tren.
- Tanda 2 sobre stack/b1: Skeleton, Progress, EmptyState y Pagination, y después el cableado de index.ts y README.
- PR #66 rojo por una carrera en lint-parallel (term_removes_the_temp_dir): arreglo en curso.

FALTA, en orden:
1. Cerrar las tandas 1 y 2 por el tren: un PR por tanda.
2. Resto de la fase 1, como change plan validado con plan-dag:
   - componentes Divider, Menu, DataTable, AppBar y Num;
   - docs/Storybook (Foundations, Components, Patterns, contraste, cobertura de stories, changesets), si STATE.md no lo da por hecho;
   - el gate que cruza los flujos del spec con los specs de Playwright;
   - la demo e2e en demos/ con FAIL 0 y cada gate nuevo en RED bajo mutación.
3. Fase 0 real: A/B con y sin la skill, n≥5, held-out, con intervalos; non-vacuity con una skill saboteada.
4. Fase 4 Codex: hosts.md, núcleo neutral, install.sh --host, smoke headless. Sin auth de Codex: "needs input:" y seguir con lo demás.
5. CI: cada check en menos de 15 s y el total en menos de 1 min, con caché por contenido.
6. Después, fase 2 indefinida: paper → PoC → skill → eval → PR.

FRAMEWORK (notes/swarm-orchestration-adopted.md):
- El plan es un DAG validado con plan-dag.py.
- Una tarea por agente, con archivos disjuntos.
- Sonnet implementa con un chequeo acotado (~15 s).
- Opus revisa cada diff en paralelo y muta solo el check nuevo.
- integration-train.py junta la tanda y corre la suite completa UNA vez en el contenedor, con bisección si sale rojo.
- La tanda arranca en 4 tareas: +1 por cada verde, a la mitad en rojo.
- Un PR por tanda, un commit por tarea.
- Medir: corridas de la suite por cambio (<1), % del tiempo de los agentes en gates (<10%), concurrencia y flakes.

REGLAS:
- Los gates pesados nunca en el host: contenedor Linux, --cpus 2, no root, de a uno, con --pids-limit y timeout.
- Mutación para cada gate.
- Reproducir antes de arreglar; un flake no se reintenta.
- Secret scan con la versión que pinea CI antes de cada commit.
- Nunca push a master, merge ni marcar ready: cuando está verde y CLEAN, le paso a Matías el comando.
- PRs y commits en inglés.
- Nunca tocar contenedores ni archivos ajenos.
- Nada de Terrace.
- Nunca leer ~/.claude*, ~/.codex ni ~/.ssh.
- Sin nombres de marca en el DS.
- Limpiar los artefactos.

PARAR cuando las fases 0, 1 y 4 estén cumplidas con evidencia en STATE.md, cuando algo necesite mi input ("needs input:") o después de 60 turnos.
