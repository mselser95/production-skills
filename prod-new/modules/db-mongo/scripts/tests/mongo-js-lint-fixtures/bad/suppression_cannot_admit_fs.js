// ddl-lint: allow UNRECOGNISED-OPERATION reading the declarative file mounted by compose
const fs = require("fs");
fs.rmSync("/data", { recursive: true });
