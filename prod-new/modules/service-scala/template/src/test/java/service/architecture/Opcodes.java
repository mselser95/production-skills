package service.architecture;

import java.lang.classfile.ClassFile;
import java.lang.classfile.Instruction;
import java.lang.classfile.Opcode;
import java.util.ArrayList;
import java.util.List;

/**
 * The one Java file of the template. The JDK's class-file API (final since JDK 24) is what reads opcodes without a
 * third-party bytecode library, and the Scala 3 compiler cannot load it (a cyclic reference in the JDK's own signatures),
 * so the scan of opcodes lives here and the rules that use it are Scala.
 */
public final class Opcodes {
  private Opcodes() {}

  /** One line per forbidden opcode in the class: the null constant and the monitor instructions. */
  public static List<String> forbidden(byte[] classBytes, String className) {
    var model = ClassFile.of().parse(classBytes);
    var out = new ArrayList<String>();
    for (var method : model.methods()) {
      var code = method.code();
      if (code.isEmpty()) {
        continue;
      }
      for (var element : code.get()) {
        if (element instanceof Instruction i) {
          var where = className + "." + method.methodName().stringValue();
          if (i.opcode() == Opcode.ACONST_NULL) {
            out.add(where + ": uses the null constant");
          } else if (i.opcode() == Opcode.MONITORENTER || i.opcode() == Opcode.MONITOREXIT) {
            out.add(where + ": uses a monitor (synchronized)");
          }
        }
      }
    }
    return out;
  }
}
