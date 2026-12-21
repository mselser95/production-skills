# Decisiones del dueño que bloquean el aterrizaje (2026-12-21)

Un solo lugar. Orden: por cantidad de ramas que destraba. Todo está estacionado, nada empujado.
Base: master 388940f0 (ROJO). Tren: `/Users/matiasselser/.claude-bloxroute/jobs/d1e79d60/tmp/landing-train-v2.md`.
Cifras de STATE.md lotes 98-100 y del tren v2. Lo que no pude verificar aquí dice "sin medir".

## D1. p347: arreglo del rojo de master (cc761f61)
- Pregunta: ¿autorizas aterrizar p347 con PREPUSH_RED_MASTER=fix? Edita un fixture existente (`benchmarks/eval/selftest.d/g29.sh`, +1 línea), `artifact-secret-scan-selftest.sh` (+33) y `.github/workflows/pr.yaml` (4 líneas de comentario más `provenance: false`).
- Importa: master lleva rojo desde 388940f0 y el guard bloquea todo push. p347 es ancestro de p374/p400 y destraba las 18 ramas del tren (las 18 probadas solas, 0 conflictos).
- Recomendado: SI. Causa medida: la atestación de procedencia embebe los mensajes de commit, y el escaneo se puso rojo por contenido ajeno a la imagen (7170f155 vs 29c1ca87).
- Si se aprueba: `export PREPUSH_RED_MASTER=fix; land-lock.sh --refresh bash -c 'git fetch -q origin && git merge --no-edit origin/master && git push origin HEAD:refs/heads/master'` desde la rama p347 (cc761f61).
- Si se rechaza: master sigue rojo, ninguna otra rama puede entrar (la guarda lo prohíbe).

## D2. Aterrizar la pila del guard a225f909 (p408v)
- Pregunta: ¿aceptas la tasa de falsos "ask"?
- Importa: validación adversarial independiente, 950 formas: 0 regresiones vs master, 124 formas nuevas que ahora preguntan, 0 caídas, el límite de tiempo se cumple (500 `(` anidados: 4,06 s ASK; master se cuelga 30 s). Falsos asks 307 -> 483 en el corpus retenido. Arranque en frío +28 ms (33 -> 61 ms). Master tiene 239 bypass de recall y 3/1/3 casos; la pila 0.
- Recomendado: SI aterrizar; el arranque se arregla después con p426 (lanzador fino + .pyc, ~26-30 ms) y el parser mejora el ruido (no exenciones: eximir las 3 familias top quita ~20 y reabre `sudo tee "$f"`).
- Si se aprueba: tras p347 y las ramas listas, mergear a225f909, `PREPUSH_HEAVY=ok` con sellos al día; luego re-grabar el ratchet shell-diff (queda vacío) y recomputar filas p405.
- Si se rechaza: master conserva los 239 bypass; p414, p426 y el ratchet quedan bloqueados (dependen de la pila).

## D3. Scanner p424 9a319ebe reemplaza a p410
- Pregunta: ¿aterrizar p424 en vez de p410? Obliga a editar la línea 114 de `secret-rules-selftest.sh` de master (test existente).
- Importa: p410 NO pasa lint (shellcheck -S warning: 0 hallazgos en master, hallazgos nuevos en 12 archivos; `make lint` saldría rojo). p424 desciende de p410 y lo corrige. Precisión 107 -> 107, recall 120/120 en s1-s3, 0/48 señuelos.
- Recomendado: SI, p424 y no p410.
- Si se aprueba: mergear 9a319ebe; editar la línea 114 como en la rama; p405 va al final.
- Si se rechaza: se queda el escáner de master (recall 76,7 % / precisión 79,5 % en toml por defecto) y p405/p374/p400 no entran.

## D4. `artifact-secret-scan-selftest.sh:87` (check vacuo en master)
- Pregunta: ¿se mantiene la línea tal cual y se añade el reemplazo estricto como caso NUEVO (así lo hace p410/p424), o se edita la línea 87?
- Importa: el check de cableado de upload-artifact da verde siempre (`$(...)` en el nombre reinicia `$?`): es 1 de 3 vacuos hallados.
- Recomendado: dejarla verbatim y que el caso nuevo sea el estricto (ningún test existente se toca).
- Si se aprueba: nada más; ya está en la rama.
- Si se rechaza (editarla): hace falta tu autorización explícita de edición de test existente.

## D5. `7bee6f8a`: edición de `secret-rules-selftest.sh`
- Pregunta: ¿apruebas esa edición del test existente (cierra bypasses del review de 40a36993)?
- Importa: sin ella p374/p400 no cierran los bypasses del escáner; va con D3.
- Recomendado: SI. Si se aprueba: viaja en p400/p424. Si se rechaza: se descartan esos casos y el recall baja a 80,5 % (master).

## D6. Binario oficial de gitleaks
- Pregunta: ¿permites descargar el binario oficial 8.21.2 (el modo automático lo bloqueó)?
- Importa: el job usa un build local `go install` de 8.21.2, no el oficial; el host tiene 8.30.1, que dio veredictos distintos en selftests.
- Recomendado: SI, con checksum publicado. Si se aprueba: bajar a `tmp/gl-pinned/` y comparar versión. Si se rechaza: se sigue con el build local (riesgo: difiere del de CI).

## D7. PyYAML y actionlint en el host
- Pregunta: ¿instalo PyYAML (venv) y actionlint (pin de CI)?
- Importa: sin PyYAML `pr-workflow-graph-selftest` sale 2 y el push se bloquea; p439 host-deps-check lo detecta (también shellcheck 0.11.0 vs pin 0.10.0).
- Recomendado: SI, en venv y en un directorio de herramientas, sin `install.sh`. Si se rechaza: cada push usa un venv por agente (como ahora) y actionlint sigue sin correr aquí.

## D8. Presupuestos de tiempo
- `host-live-smoke`: 249,5 s de CPU (229,9 sys), peso registrado 29, presupuesto 60 s. `prepush-guard`: 61,3 s de CPU (29,6 user + 31,7 sys, p432 con `/usr/bin/time -l` en master), peso registrado 38.
- Recomendado: fila de excepción en `benchmarks/time-budget.tsv` (host-live-smoke) y arreglar prepush-guard (-1 s). Si se rechaza: la suite se parte, más trabajo.

## D9. Los 2 mutantes no-op y `grade_traps-selftest.sh:72`
- Pregunta: ¿se editan 2 tests existentes con no-op real (`doc-templates-selftest:104`, `card-coverage-selftest:121`, hallados por el barrido de p421b: un patrón anclado que nunca coincide, y `s/x/&/`, identidad; ambos redundantes, al lado hay un mutante real) y la línea GREPQ de `grade_traps-selftest.sh:72`?
- Importa: son hallazgos de higiene en master; ninguna se tocó (regla: tests existentes no se editan).
- Recomendado: SI, con los reemplazos de p421 y fix portable de GREPQ. Si se rechaza: quedan como deuda anotada y el gate de higiene necesita fila de ratchet.

## D10. ADR-0002, ADR-0003 (y 0004 cuando llegue)
- ADR-0002 (guard + sandbox, p420 2f3bf260) y ADR-0003 (arranque en frío, p436 92f01183) están "proposed".
- Recomendado: aceptar ambos; 0004 se decide al aterrizar. Si se rechazan: se quedan propuestos y D2/p426 pierden respaldo documental.

## D11. Ajuste del sandbox
- Pregunta: ¿activar el sandbox de Claude Code (apagado por defecto)? Confina escrituras y red, no lecturas ni env; "no es frontera de seguridad".
- Recomendado: contenedor/VM + sandbox + guard como capa de confirmación (ADR-0002). Si se rechaza: solo el guard de texto.

## D12. Extensión de alcance del guard
- Huecos compartidos (master y pila los permiten): `python -c`, perl/node, tmux/ssh/chroot, alias/PATH, reescritura de historial git, push a rama no protegida, `dd`/`sed -i`/`> x`, kubectl apply/patch, terraform apply, helm upgrade, docker -v /:/h, gh repo delete.
- Recomendado: NO ampliar ahora; aterrizar la pila y abrir un ticket por familia. Si se aprueba ampliar: son familias nuevas de falsos asks (sin medir).

## D13. Redacción de filas p405 (v6/v7)
- Pregunta: ¿apruebas las 32 filas de pinned-tool (`tmp/p405-landing-rows-v6.tsv`; razones precisas propuestas en `tmp/p405-landing-rows-v6-reasons.tsv`: 18 mejoradas, 0 marcadas como problema real; las v7 llegan con la fusión de prueba v7)?
- Importa: con ellas "0 unexplained" y su selftest 206 ok. Recomendado: usar las razones propuestas. Recomputar con `pinned-tool-lint.sh --counts` en el árbol final, nunca a mano. Si no: p405 no aterriza.

## D14. Preguntas viejas pendientes
- `cp -i a /etc/hosts` e `install -C/--compare` a destino protegido; `git tag -d` (ASK en tag de release o varios, ALLOW en uno solo): 4 filas de commands.tsv (~1268, 1466, 1288, 1486).
- Editar `scripts/ci-mutation-shard-selftest.sh` (lo cambia p379).
- Presupuesto de graders USD 26-52; aprobar graders v2 (p391) bajo el protocolo de p394, o repetir confirmatorio.
- Autor de las tareas held-out (tercero independiente).
- p398 (diseño de escaneo, nota de 180 líneas): adoptar o no. p376: edita 3 tests existentes. p375 borra 3 aserciones (74 -> 71).
- Acuerdo de datos SecretBench. CI: instalar zsh/dash/bubblewrap.
- Recomendado: aprobar `tag -d` y los 4 rows, p398, p376 y p375; el resto según presupuesto. Si se rechaza: cada rama queda parqueada y sus filas de registro no entran.
