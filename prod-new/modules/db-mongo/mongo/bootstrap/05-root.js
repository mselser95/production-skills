/* eslint-env mongo */
// First user through the localhost exception; later runs authenticate instead. Run by init.sh before the roles.
// The password is read from its secret FILE inside this process: it is on no argv and in no environment (ps, /proc/<pid>/environ, docker inspect).
// mongosh scripts may require() Node built-ins: https://www.mongodb.com/docs/mongodb-shell/write-scripts/ (migrate.js already does for fs).
const secret = (path) => require("fs").readFileSync(path, "utf8").replace(/\n+$/, "");
const a = db.getSiblingDB("admin");
const rootPw = secret("/run/secrets/mongo_root_password");
try { a.auth("root", rootPw) } catch (e) { a.createUser({user: "root", pwd: rootPw, roles: ["root"]}) }
