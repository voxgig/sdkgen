package JAVAPACKAGE.sdktest;

// The storage of a file that goes by a link, as the far end of an upload session at each
// URL, in the dialect that its links open.

import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.merged;

import java.io.IOException;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.sdktest.LinkFar.Answer;
import JAVAPACKAGE.sdktest.LinkFar.Req;

final class SessionFar implements Answer {

  private static final Pattern RANGE = Pattern.compile("bytes (\\d+)-\\d+/(\\d+)");

  /** An upload session: where it is, what each append gave it, and whether it is over. */
  static final class Held {
    final List<Long> took = new ArrayList<>();
    final MessageDigest hash;
    volatile long at = 0;
    volatile boolean done = false;
    volatile boolean gone = false;

    private Held() throws Exception {
      this.hash = MessageDigest.getInstance("SHA-256");
    }

    String sum() throws Exception {
      return this.at + " " + HexFormat.of().formatHex(
          ((MessageDigest) this.hash.clone()).digest());
    }
  }

  final String dialect;
  final LinkSite site;
  // How long a session says that its file is, where it does.
  Integer length = null;

  private final Map<String, Held> sessions = new LinkedHashMap<>();
  // Of the nth append since the plan, the bytes that are kept, and what answers it instead.
  private final Map<Integer, Long> keeps = new LinkedHashMap<>();
  private final Map<Integer, Answer> breaks = new LinkedHashMap<>();
  private int appends = 0;

  SessionFar(LinkSite site, String dialect) {
    this.site = site;
    this.dialect = dialect;
    site.store = this;
  }

  // The usual answers from here on. What the sessions have stays.
  synchronized SessionFar plan() {
    this.site.plan();
    this.appends = 0;
    this.keeps.clear();
    this.breaks.clear();
    return this;
  }

  synchronized SessionFar afresh() {
    this.sessions.clear();
    return plan();
  }

  synchronized SessionFar keeps(int nth, long bytes) {
    this.keeps.put(nth, bytes);
    return this;
  }

  synchronized SessionFar breaks(int nth, Answer answer) {
    this.breaks.put(nth, answer);
    return this;
  }

  // The session that the nth link opens.
  synchronized Held session(int n) {
    return this.sessions.get("/files/take?sig=" + CorpusCase.signature(n));
  }

  @Override
  public void to(Req req) throws Exception {
    Held one;
    synchronized (this) {
      one = this.sessions.get(req.url);
      if (one == null) {
        one = new Held();
        this.sessions.put(req.url, one);
      }
    }
    if (one.gone || "DELETE".equals(req.method)) {
      int status = one.gone ? 404 : 204;
      one.gone = true;
      req.reply(status, Map.of(), "");
      return;
    }
    Matcher part = RANGE.matcher(req.headers.getOrDefault("content-range", ""));
    boolean ranged = part.matches();
    if (!ranged && !"PATCH".equals(req.method)) {
      holds(req, one, 200);
      return;
    }
    long first = Long.parseLong(ranged ? part.group(1) : req.headers.get("upload-offset"));
    long left;
    Answer own;
    synchronized (this) {
      int nth = ++this.appends;
      left = this.keeps.getOrDefault(nth, Long.MAX_VALUE);
      own = this.breaks.get(nth);
    }
    if (first != one.at) {
      req.reply(409, Map.of(), "");
      return;
    }
    append(req, one, left);
    one.took.add(one.at - first);
    one.done = ranged ? one.at == Long.parseLong(part.group(2))
        : "?1".equals(req.headers.get("upload-complete"))
            && Long.parseLong(req.headers.get("content-length")) == one.at - first;
    if (own == null) {
      holds(req, one, 202);
    }
    else {
      own.to(req);
    }
  }

  private static void append(Req req, Held one, long left) {
    long rest = left;
    try {
      for (byte[] piece = req.next(); piece != null; piece = req.next()) {
        int kept = (int) Math.min(rest, piece.length);
        rest -= kept;
        one.hash.update(piece, 0, kept);
        one.at += kept;
        LinkFar.passed(one.at - kept, one.at);
      }
    }
    catch (IOException gone) {
      // What came of it is kept.
      return;
    }
  }

  private void holds(Req req, Held one, int status) throws IOException {
    Map<String, Object> json = map("content-type", "application/json");
    boolean answers = List.of("google", "graph").contains(this.dialect);
    if (one.done && answers) {
      req.reply(201, json, "{\"id\":\"far-1\",\"name\":\"take.bin\"}");
    }
    else if ("graph".equals(this.dialect)) {
      req.reply(status, json, "{\"nextExpectedRanges\":[\"" + one.at + "-\"]}");
    }
    else if (answers) {
      req.reply(308, 0 == one.at ? Map.of() : map("range", "bytes=0-" + (one.at - 1)), "");
    }
    else {
      req.reply(204, merged(map("upload-offset", one.at, "tus-resumable", "1.0.0"),
          "ietf".equals(this.dialect) ? map("upload-complete", one.done ? "?1" : "?0") : Map.of(),
          this.length == null ? Map.of() : map("upload-length", this.length)), "");
    }
  }
}
