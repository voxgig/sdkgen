package JAVAPACKAGE.sdktest;

// The content rule a file flow's steps share with apidef, which pins the same
// rows in its own content fixture: bytes as hex, text as a JSON string.

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.HexFormat;

import org.junit.jupiter.api.Test;

import JAVAPACKAGE.utility.struct.Struct;

public class FileContentTest {

  private static final Object[][] ROWS = {
    {"bytes", 8, 0, "000007070e0e1515"},
    {"bytes", 6, 250, "fafa01010808"},
    {"bytes", 1, 9, "09"},
    {"bytes", 0, 3, ""},
    {"text", 6, 0, "\"  ''..\""},
    {"text", 4, 94, "\"~~%%\""},
    {"text", 3, 95, "\"\\n\\n&\""},
  };

  @Test
  public void followsTheRule() {
    for (Object[] row : ROWS) {
      Object got = RunnerSupport.fileContent((String) row[0], (Integer) row[1], (Integer) row[2]);
      String shown = "bytes".equals(row[0]) ? HexFormat.of().formatHex((byte[]) got)
          : Struct.jsonify(got);
      assertEquals(row[3], shown, row[0] + " " + row[1] + " " + row[2]);
    }
  }

  @Test
  public void aFullWriteHoldsEachPairTheRulePromises() {
    String hex = HexFormat.of().formatHex((byte[]) RunnerSupport.fileContent("bytes", 512, 1));
    for (String pair : new String[] {"00", "ff", "0d", "0a", "22", "2d"}) {
      boolean found = false;
      for (int i = 0; i + 4 <= hex.length(); i += 2) {
        if (hex.substring(i, i + 4).equals(pair + pair)) {
          found = true;
        }
      }
      assertTrue(found, pair);
    }
    String text = (String) RunnerSupport.fileContent("text", 192, 1);
    for (String pair : new String[] {"\n\n", "\"\"", "--"}) {
      assertTrue(text.contains(pair), pair);
    }
    System.out.println("filecontent: ran " + ROWS.length + " row(s), 0 failed");
  }
}
