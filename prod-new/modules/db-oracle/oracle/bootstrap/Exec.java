// Exec.java - the migration EXECUTOR. Single file, run by the image's own JDK as a source program (`java -cp ojdbc11.jar Exec.java ...`, JEP 330: compiled in memory,
// no class file is written, no build tool, no dependency beyond the JDBC driver the image already ships).
//
// WHY THIS EXISTS: a migration file used to reach SQL*Plus, an INTERPRETER with its own commands (CONNECT, HOST, @, #...), abbreviations, terminators, blank-line and line-length
// rules. Every rule the reader added was one more differential between what the reader checked and what the client did. This program replaces the client for migrations:
// the JDBC driver has no client commands. A text it is given is SQL, sent to the server with Statement.execute, or a server error.
//
// CONTRACT
//   argv   : SERVICE (host:port/service)  USER  SECRET_FILE  DDL_LOCK_TIMEOUT_SECONDS  STATEMENT_TIMEOUT_SECONDS    -- no secret on argv; the password is read from SECRET_FILE here.
//   stdin  : `COUNT n` then exactly n lines, each the BASE64 of one UTF-8 statement (no trailing `;`), then end of input. oracle_sql.py is the ONLY parser that produces it.
//            The count is verified BEFORE anything runs: a short, long or malformed input executes nothing (exit 2).
//   effect : connect as USER (autoCommit on: DDL commits implicitly, DML commits per statement), `ALTER SESSION SET ddl_lock_timeout`, then for each statement, in order, ONE
//            Statement.execute(text) with escape processing OFF (no `{call}`, `{fn}`, `{d}` rewriting). No executeBatch, no substitution, no splitting, no interpretation.
//   exit   : 0 all executed; 1 a statement or the connection failed (the ORA- line is printed, nothing after it runs); 2 bad framing or arguments.
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.nio.ByteBuffer;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.Properties;
import java.util.regex.Pattern;

public class Exec {
    static int bad(String m) { System.err.println("REFUSE: executor: " + m); return 2; }

    static String firstLine(String s) {
        if (s == null) return "";
        int i = s.indexOf('\n');
        return (i < 0 ? s : s.substring(0, i)).trim();
    }

    public static void main(String[] a) throws Exception { System.exit(run(a)); }

    static int run(String[] a) throws Exception {
        if (a.length != 5) return bad("usage: Exec SERVICE USER SECRET_FILE DDL_LOCK_TIMEOUT STATEMENT_TIMEOUT");
        String svc = a[0], user = a[1];
        if (!Pattern.matches("[A-Za-z0-9_.-]{1,253}:[0-9]{1,5}/[A-Za-z0-9_.-]{1,64}", svc)) return bad("service must be host:port/service");
        if (!Pattern.matches("[A-Za-z][A-Za-z0-9_]{0,29}", user)) return bad("bad user name");
        int ddlWait, stmtTimeout;
        try { ddlWait = Integer.parseInt(a[3]); stmtTimeout = Integer.parseInt(a[4]); } catch (NumberFormatException e) { return bad("timeouts are whole seconds"); }
        if (ddlWait < 0 || ddlWait > 86400 || stmtTimeout < 1 || stmtTimeout > 86400) return bad("timeout out of range");

        // the framing first: nothing is connected or executed unless the whole input is well formed and holds exactly COUNT statements
        BufferedReader in = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.US_ASCII));
        String head = in.readLine();
        if (head == null || !Pattern.matches("COUNT [0-9]{1,6}", head)) return bad("the first line must be `COUNT n`");
        int n = Integer.parseInt(head.substring(6));
        if (n < 1) return bad("COUNT must be at least 1");
        List<String> stmts = new ArrayList<>();
        for (int i = 0; i < n; i++) {
            String l = in.readLine();
            if (l == null) return bad("input ended after " + i + " of " + n + " statements");
            byte[] raw;
            try { raw = Base64.getDecoder().decode(l); } catch (IllegalArgumentException e) { return bad("statement " + (i + 1) + " is not base64"); }
            String text;
            try { text = StandardCharsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT).onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(raw)).toString(); }
            catch (CharacterCodingException e) { return bad("statement " + (i + 1) + " is not UTF-8"); }
            if (text.trim().isEmpty()) return bad("statement " + (i + 1) + " is empty");
            stmts.add(text);
        }
        if (in.readLine() != null) return bad("more input than COUNT " + n);

        // the credential: a file read here, never argv, never the environment; same shape rule as lib.sh read_secret
        String pw = new String(Files.readAllBytes(Paths.get(a[2])), StandardCharsets.UTF_8);
        if (!Pattern.matches("[A-Za-z0-9_#.+-]{12,128}", pw)) return bad("secret file: 12-128 characters from [A-Za-z0-9_#.+-] on one line");

        Properties p = new Properties();
        p.setProperty("user", user);
        p.setProperty("password", pw);
        p.setProperty("oracle.jdbc.timezoneAsRegion", "false");
        p.setProperty("oracle.net.CONNECT_TIMEOUT", "20000");
        p.setProperty("oracle.jdbc.ReadTimeout", String.valueOf((stmtTimeout + 30) * 1000));
        try (Connection c = DriverManager.getConnection("jdbc:oracle:thin:@//" + svc, p)) {
            c.setAutoCommit(true);
            try (Statement s = c.createStatement()) {
                s.setEscapeProcessing(false);
                s.execute("ALTER SESSION SET ddl_lock_timeout = " + ddlWait);
            }
            int done = 0;
            for (String sql : stmts) {
                try (Statement s = c.createStatement()) {
                    s.setEscapeProcessing(false);
                    s.setQueryTimeout(stmtTimeout);
                    s.execute(sql);
                } catch (SQLException e) {
                    System.out.println(firstLine(e.getMessage()).replace(pw, "<redacted>"));
                    System.err.println("REFUSE: statement " + (done + 1) + " of " + n + " failed on the server (ORA-" + String.format("%05d", e.getErrorCode()) + "); " + done + " ran before it");
                    return 1;
                }
                done++;
            }
            System.out.println("executed " + done + " of " + n);
            return 0;
        } catch (SQLException e) {
            System.out.println(firstLine(e.getMessage()).replace(pw, "<redacted>"));
            System.err.println("REFUSE: executor: could not connect or run: ORA-" + String.format("%05d", e.getErrorCode()));
            return 1;
        }
    }
}
