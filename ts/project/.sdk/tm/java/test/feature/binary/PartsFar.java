package JAVAPACKAGE.sdktest;

// The far ends of a file that goes in numbered parts: the API of the uploads of one entity,
// by the facts that a case states for it, and the storage that their links lead to. Each
// request is held against what the model gives it.

import static JAVAPACKAGE.sdktest.BinaryTest.mapOf;
import static JAVAPACKAGE.sdktest.CorpusCase.list;
import static JAVAPACKAGE.sdktest.CorpusCase.map;
import static JAVAPACKAGE.sdktest.CorpusCase.member;
import static JAVAPACKAGE.sdktest.CorpusCase.merged;
import static JAVAPACKAGE.sdktest.CorpusCase.same;
import static JAVAPACKAGE.sdktest.CorpusCase.signature;
import static JAVAPACKAGE.sdktest.CorpusCase.text;
import static JAVAPACKAGE.sdktest.PartsUploads.factsOf;
import static JAVAPACKAGE.sdktest.PartsUploads.kindOf;
import static JAVAPACKAGE.sdktest.PartsUploads.pointsOf;
import static JAVAPACKAGE.sdktest.PartsUploads.textsOf;
import static JAVAPACKAGE.sdktest.PartsUploads.valueOf;

import java.io.ByteArrayOutputStream;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Base64;
import java.util.Collections;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeMap;
import java.util.function.Consumer;
import java.util.function.Function;
import java.util.function.UnaryOperator;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import JAVAPACKAGE.sdktest.LinkFar.Answer;
import JAVAPACKAGE.sdktest.LinkFar.Ends;
import JAVAPACKAGE.sdktest.LinkFar.Req;
import JAVAPACKAGE.utility.Json;

@SuppressWarnings({"unchecked"})
final class PartsFar {

  // The answer to a request that was taken is lost, late, or cut short.
  static final Ends LOST = (req, status, headers, body) -> {};
  static final Ends LATE = (req, status, headers, body) -> req.hold();
  static final Ends SHORT = (req, status, headers, body) -> {
    req.begin(status, merged(headers, map("content-length", body.length + 10)));
    req.send(body);
  };

  private static final byte[] TAPE = taped();

  // The largest file that the API keeps, beside its length and its digest.
  private static final int KEPT = 100000;
  private static final Map<String, String> HASHES =
      Map.of("md5", "MD5", "sha1", "SHA-1", "sha256", "SHA-256", "sha512", "SHA-512");
  private static final Pattern NAME = Pattern.compile("; name=\"([^\"]*)\"", Pattern.CASE_INSENSITIVE);
  private static final Pattern FILE =
      Pattern.compile("; filename=\"([^\"]*)\"", Pattern.CASE_INSENSITIVE);
  private static final Pattern TYPE =
      Pattern.compile("(?im)^content-type: *(\\S+)");

  /** A part as it came: where in its file it is, and what a completion is to list of it. */
  record Piece(long offset, long size, byte[] data, Object entry) {}

  /** An upload that the API has opened, with each part as often as it came. */
  static final class Upload {
    final String id;
    final Map<String, Object> record;
    private final List<Piece> came = new ArrayList<>();
    private final MessageDigest hash = LinkFar.sha256();
    private long total = 0;
    private boolean gone = false;

    private Upload(String id, Map<String, Object> record) {
      this.id = id;
      this.record = record;
    }

    // The last version of each part, in the order of the file.
    synchronized List<Piece> pieces() {
      Map<Long, Piece> last = new TreeMap<>();
      this.came.forEach((piece) -> last.put(piece.offset(), piece));
      return List.copyOf(last.values());
    }

    List<Long> sizes() {
      return pieces().stream().map(Piece::size).toList();
    }

    long size() {
      return sizes().stream().mapToLong(Long::longValue).sum();
    }

    byte[] file() {
      ByteArrayOutputStream out = new ByteArrayOutputStream();
      pieces().forEach((piece) -> out.writeBytes(piece.data()));
      return out.toByteArray();
    }

    // What came in all, as it came.
    synchronized String sum() {
      return this.total + " " + HexFormat.of().formatHex(this.hash.digest());
    }

    private synchronized void takes(byte[] bytes) {
      this.hash.update(bytes);
      this.total += bytes.length;
      LinkFar.passed(this.total - bytes.length, this.total);
    }

    private synchronized void put(Piece piece) {
      this.came.add(piece);
    }

    synchronized void lose(long offset) {
      this.came.removeIf((piece) -> offset == piece.offset());
    }
  }

  /** The operation that a request is of, with what it is given by the model's names. */
  private record Meant(String role, Map<String, Object> op, Map<String, Object> point,
      Map<String, Object> args) {}

  /** What a link is for: an upload, what it was asked for with, and the record it came in. */
  private record Lead(Upload upload, Map<String, Object> args, Map<String, Object> record) {}

  private final PartsSite site;
  private final List<Upload> uploads = new ArrayList<>();
  private final Map<String, Lead> leads = new LinkedHashMap<>();
  private int parts = 0;
  // What came since the plan, and what it has the ends do with the nth request of a kind.
  private final List<Req> all = new ArrayList<>();
  private final Map<String, Map<Integer, UnaryOperator<Answer>>> rules = new LinkedHashMap<>();
  // The name and the type of each file in a form.
  private final List<List<String>> names = new ArrayList<>();

  PartsFar(PartsSite site) {
    this.site = site;
  }

  // No run of these bytes comes twice, so a part says itself where it stands.
  static byte[] tape() {
    return TAPE.clone();
  }

  static byte[] tape(long size) {
    return Arrays.copyOf(TAPE, (int) size);
  }

  private static byte[] taped() {
    ByteArrayOutputStream out = new ByteArrayOutputStream();
    for (int n = 0; n < 90; n++) {
      out.writeBytes(LinkFar.sha256().digest(("block " + n).getBytes(StandardCharsets.UTF_8)));
    }
    return Arrays.copyOf(out.toByteArray(), PartsSessionTest.SIZE);
  }

  synchronized void plan() {
    this.all.clear();
    this.rules.clear();
    this.names.clear();
  }

  // What is done with the nth request of a kind in place of the usual.
  synchronized void rule(String role, int nth, UnaryOperator<Answer> own) {
    this.rules.computeIfAbsent(role, (name) -> new LinkedHashMap<>()).put(nth, own);
  }

  static UnaryOperator<Answer> ending(Ends how) {
    return (usual) -> (req) -> {
      req.ends = how;
      usual.to(req);
    };
  }

  // The API loses a part of its last upload before it answers.
  UnaryOperator<Answer> dropping(int index) {
    return (usual) -> (req) -> {
      last().lose(index * this.site.part);
      usual.to(req);
    };
  }

  synchronized List<Upload> uploads() {
    return List.copyOf(this.uploads);
  }

  Upload last() {
    List<Upload> all = uploads();
    return all.get(all.size() - 1);
  }

  // The requests so far, but for those that ask for a link.
  synchronized List<Req> requests() {
    return this.all.stream().filter((req) -> !"ask".equals(req.role)).toList();
  }

  synchronized List<List<String>> names() {
    return List.copyOf(this.names);
  }

  // Counts a request of a kind, which the case may answer or end.
  private void ruled(Req req, String role, Answer usual) throws Exception {
    UnaryOperator<Answer> own;
    synchronized (this) {
      req.role = role;
      this.all.add(req);
      int nth = (int) this.all.stream().filter((one) -> role.equals(one.role)).count();
      own = this.rules.getOrDefault(role, Map.of()).get(nth);
    }
    (own == null ? usual : own.apply(usual)).to(req);
  }

  // The API: a part, or the link that its bytes are to go to, and what is beside the parts.
  void hand(Req req) throws Exception {
    Meant meant = meant(req, members(req));
    if (meant == null) {
      this.site.far.wrong(req.method + " " + req.url + " is no request of this upload's");
      req.reply(404, Map.of(), "");
      return;
    }
    boolean asks = "part".equals(meant.role()) && "link".equals(this.site.kind().get("bytes"));
    ruled(req, asks ? "ask" : meant.role(), (at) -> taken(at, meant));
  }

  // The storage, which takes the bytes of a part at the link that it was asked for.
  void store(Req req) throws Exception {
    Lead lead;
    synchronized (this) {
      lead = this.leads.get(req.url);
    }
    if (lead == null) {
      this.site.far.wrong("no link leads to " + req.url);
      req.reply(404, Map.of(), "");
      return;
    }
    ruled(req, "part", (at) -> at.reply(200,
        keep(lead.upload(), lead.args(), came(at, lead.upload(), null), lead.record()), ""));
  }

  // What a request has in a form or as JSON, by name.
  private Map<String, Object> members(Req req) {
    String media = req.headers.getOrDefault("content-type", "");
    boolean json = media.startsWith("application/json");
    if (!json && !media.startsWith("multipart/")) {
      return Map.of();
    }
    req.read();
    if (json) {
      return merged(Json.parseOrNull(new String(req.body, StandardCharsets.UTF_8)));
    }
    Map<String, Object> out = new LinkedHashMap<>();
    String mark = "--" + media.split("boundary=")[1].split(";")[0].replace("\"", "");
    String[] parts = req.text().split(Pattern.quote(mark));
    for (String part : Arrays.copyOfRange(parts, 1, parts.length - 1)) {
      int at = part.indexOf("\r\n\r\n");
      String head = part.substring(0, at);
      Matcher name = NAME.matcher(head);
      if (name.find()) {
        out.put(name.group(1), part.substring(at + 4, part.length() - 2));
      }
      Matcher file = FILE.matcher(head);
      if (file.find()) {
        Matcher type = TYPE.matcher(head);
        synchronized (this) {
          this.names.add(Arrays.asList(file.group(1), type.find() ? type.group(1) : null));
        }
      }
    }
    return out;
  }

  // The operation that a request is of: the one whose endpoint asks for the most of what it
  // is given, and that of a part before the plain load that it can share one with.
  private Meant meant(Req req, Map<String, Object> sent) {
    Meant found = null;
    int most = -1;
    for (String role : List.of("part", "complete", "abort", "held", "open", "load")) {
      Map<String, Object> op = mapOf(factsOf(this.site.entity), role);
      if (op.isEmpty() && List.of("open", "load").contains(role)) {
        op = map("op", "open".equals(role) ? "create" : role);
      }
      for (Map<String, Object> point : op.isEmpty() ? List.<Map<String, Object>>of()
          : pointsOf(this.site.entity, op)) {
        Map<String, Object> args = given(point, req, sent);
        List<Object> asks = PartsApi.asks(point);
        if (args != null && most < asks.size()
            && asks.stream().allMatch((name) -> args.get(name) != null)) {
          found = new Meant(role, op, point, args);
          most = asks.size();
        }
      }
    }
    return found;
  }

  // What a request gives an endpoint, or null where it is another's.
  private static Map<String, Object> given(Map<String, Object> point, Req req,
      Map<String, Object> sent) {
    String[] at = req.url.split("\\?", 2);
    String[] path = at[0].substring(1).split("/", -1);
    List<Object> parts = list(point.get("parts"));
    if (!req.method.equals(point.get("method")) || path.length != parts.size()) {
      return null;
    }
    Map<String, Object> out = merged(sent);
    for (int i = 0; i < path.length; i++) {
      String part = String.valueOf(parts.get(i));
      String has = URLDecoder.decode(path[i].replace("+", "%2B"), StandardCharsets.UTF_8);
      if (part.startsWith("{")) {
        out.put(part.substring(1, part.length() - 1), has);
      }
      else if (!part.equals(has)) {
        return null;
      }
    }
    Map<String, Object> query = PartsApi.searched(at.length < 2 ? "" : at[1]);
    for (String kind : List.of("query", "header")) {
      for (Object arg : list(mapOf(point, "args").get(kind))) {
        String name = (String) member(arg, "name");
        String wire = PartsApi.wireOf(arg, name);
        Object value = "query".equals(kind) ? query.get(wire)
            : req.headers.get(wire.toLowerCase(Locale.ROOT));
        if (value != null) {
          out.put(name, value);
        }
      }
    }
    return out;
  }

  private static String shown(Object value) {
    return value instanceof Number && ((Number) value).longValue() == ((Number) value).doubleValue()
        ? String.valueOf(((Number) value).longValue()) : value == null ? "" : String.valueOf(value);
  }

  private void agrees(String name, String role, Map<String, Object> args, Object want) {
    if (!shown(want).equals(shown(args.get(name)))) {
      this.site.far.wrong("the " + name + " of a " + role + " is " + text(args.get(name))
          + ", not " + text(want));
    }
  }

  // Holds what the model's braces stand for in an operation against what it was given.
  private void stands(String role, Map<String, Object> op, Map<String, Object> args,
      Map<String, Object> values) {
    mapOf(op, "fields").forEach((name, text) -> {
      if (((String) text).contains("{")) {
        agrees(name, role, args, valueOf((String) text, values, null));
      }
    });
  }

  private static void says(Req req, Meant meant, Object record, Map<String, Object> headers)
      throws Exception {
    LinkSite.said(req, meant.point(), record, headers);
  }

  // An open upload is named by a value that begins with its key.
  private synchronized Upload named(Map<String, Object> args) {
    return this.uploads.stream().filter((one) -> !one.gone && args.values().stream()
        .anyMatch((value) -> one.id.equals(value) || String.valueOf(value).startsWith(one.id + "-")))
        .findFirst().orElse(null);
  }

  private void taken(Req req, Meant meant) throws Exception {
    String role = meant.role();
    if ("open".equals(role)) {
      says(req, meant, merged(opened().record, this.site.tells.get(role)), Map.of());
      return;
    }
    Upload upload = named(meant.args());
    if (upload == null) {
      req.reply(404, map("content-type", "application/json"), "{\"reason\":\"no such upload\"}");
      return;
    }
    Map<String, Object> opening = this.site.opening;
    for (Object name : meant.op().get("args") == null
        ? PartsUploads.argumentsFor(this.site.entity, role) : list(meant.op().get("args"))) {
      if (opening.get(name) != null) {
        agrees((String) name, role, meant.args(), opening.get(name));
      }
    }
    switch (role) {
      case "part" -> part(req, meant, upload);
      case "complete" -> complete(req, meant, upload);
      case "held" -> says(req, meant, listed(upload), Map.of());
      case "load" -> {
        // The record has what opened the upload, but not what the path says already.
        Map<String, Object> told = merged(opening);
        told.keySet().removeIf((name) -> list(meant.point().get("parts"))
            .contains("{" + name + "}"));
        says(req, meant, merged(told, upload.record, this.site.tells.get(role)), Map.of());
      }
      default -> {
        upload.gone = true;
        says(req, meant, upload.record, Map.of());
      }
    }
  }

  private synchronized Upload opened() {
    String id = "up-" + (1 + this.uploads.size());
    Upload upload = new Upload(id, PartsUploads.recordOf(this.site.entity,
        map("file", map("part", this.site.part)), id, null));
    this.uploads.add(upload);
    return upload;
  }

  private void part(Req req, Meant meant, Upload upload) throws Exception {
    int n;
    synchronized (this) {
      n = ++this.parts;
    }
    Map<String, Object> kind = kindOf(this.site.entity);
    boolean own = Boolean.FALSE.equals(kind.get("complete"))
        && Boolean.FALSE.equals(kind.get("apart"));
    Map<String, Object> record =
        merged(own ? upload.record : map("id", "part-" + n), this.site.more);
    textsOf(mapOf(factsOf(this.site.entity), "complete").get("item")).stream()
        .filter((path) -> !"id".equals(path) && !path.matches(".*[{:].*"))
        .forEach((path) -> RunnerSupport.place(record, path, "value-" + n, true));
    if ("link".equals(kind.get("bytes"))) {
      String to = "/parts/" + n + "?sig=" + signature(n);
      synchronized (this) {
        this.leads.put(to, new Lead(upload, meant.args(), merged(record)));
      }
      PartsApi.linked(this.site.entity, record, meant.point().get("links"), this.site.far.far + to);
      says(req, meant, record, Map.of());
      return;
    }
    Object form = "raw".equals(kind.get("bytes")) ? null
        : meant.args().get(mapOf(meant.op(), "bytes").get("field"));
    says(req, meant, record, keep(upload, meant.args(), came(req, upload, form), record));
  }

  /** The bytes of a part: how many, those of a small file, and what each hash makes of them. */
  private record Came(long size, byte[] data, Map<String, Object> hashes) {}

  // Those that a form has come as its text.
  private Came came(Req req, Upload upload, Object form) throws NoSuchAlgorithmException {
    Map<String, MessageDigest> hashes = new LinkedHashMap<>();
    for (Map.Entry<String, String> one : HASHES.entrySet()) {
      hashes.put(one.getKey(), MessageDigest.getInstance(one.getValue()));
    }
    ByteArrayOutputStream kept = new ByteArrayOutputStream();
    long[] size = {0};
    Consumer<byte[]> take = (piece) -> {
      size[0] += piece.length;
      hashes.values().forEach((hash) -> hash.update(piece));
      upload.takes(piece);
      if (this.site.size <= KEPT) {
        kept.writeBytes(piece);
      }
    };
    if (form == null) {
      req.read(take);
    }
    else {
      take.accept(((String) form).getBytes(StandardCharsets.ISO_8859_1));
    }
    return new Came(size[0], kept.toByteArray(), hashed(hashes));
  }

  // What the braces of each hash stand for, in both of its forms.
  private static Map<String, Object> hashed(Map<String, MessageDigest> hashes) {
    Map<String, Object> out = new LinkedHashMap<>();
    hashes.forEach((name, hash) -> {
      byte[] is = hash.digest();
      out.put(name, Base64.getEncoder().encodeToString(is));
      out.put(name + ":hex", HexFormat.of().formatHex(is));
    });
    return out;
  }

  // Holds what a request states of its bytes against them. Gives the headers that the
  // completion is to list.
  private Map<String, Object> keep(Upload upload, Map<String, Object> args, Came came,
      Map<String, Object> record) {
    Map<String, Object> facts = factsOf(this.site.entity);
    Object item = mapOf(facts, "complete").get("item");
    long offset = this.site.size <= KEPT && 0 < came.size()
        ? Collections.indexOfSubList(bytes(TAPE), bytes(came.data())) : upload.size();
    if (offset < 0) {
      this.site.far.wrong(came.size() + " bytes of a part are none of the file's");
      return Map.of();
    }
    long number = PartsUploads.first(this.site.entity) + offset / this.site.part;
    Map<String, Object> values = merged(map("number", number, "offset", offset, "size",
        came.size(), "range", "bytes " + offset + "-" + (offset + came.size() - 1) + "/"
            + this.site.size), came.hashes());
    stands("part", mapOf(facts, "part"), args, values);
    Map<String, Object> tags = new LinkedHashMap<>();
    textsOf(item).stream().filter((path) -> path.startsWith("header:"))
        .forEach((path) -> tags.put(path.substring(7), "\"tag-" + number + "\""));
    Function<Object, Object> told = (path) -> ((String) path).startsWith("header:")
        ? tags.get(((String) path).substring(7)) : valueOf((String) path, values, record);
    Map<String, Object> listed = merged(item);
    listed.replaceAll((name, path) -> told.apply(path));
    upload.put(new Piece(offset, came.size(), came.data(),
        item == null ? record : item instanceof String ? told.apply(item) : listed));
    return tags;
  }

  private static List<Byte> bytes(byte[] data) {
    List<Byte> out = new ArrayList<>(data.length);
    for (byte one : data) {
      out.add(one);
    }
    return out;
  }

  // The API lists its parts in records of its own, with their tags bare of quotes, and
  // without what is null. It gives the number of each only where no completion lists them.
  private List<Object> listed(Upload upload) {
    boolean lists = Boolean.TRUE.equals(kindOf(this.site.entity).get("list"));
    List<Object> out = new ArrayList<>();
    for (Piece piece : upload.pieces()) {
      Map<String, Object> entry = !lists ? map("no", PartsUploads.first(this.site.entity)
          + piece.offset() / this.site.part) : piece.entry() instanceof Map ? merged(piece.entry())
              : map("tag", piece.entry());
      entry.values().removeIf((value) -> value == null);
      out.add(PartsApi.unquoted(entry));
    }
    return out;
  }

  private void complete(Req req, Meant meant, Upload upload) throws Exception {
    Map<String, Object> op = meant.op();
    List<Object> entries = new ArrayList<>();
    upload.pieces().forEach((piece) -> entries.add(piece.entry()));
    if (upload.size() != this.site.size
        || (op.get("list") != null && !same(entries, meant.args().get(op.get("list"))))) {
      req.reply(400, map("content-type", "application/json"),
          "{\"reason\":\"not every part is here\"}");
      return;
    }
    if (this.site.size <= KEPT) {
      Map<String, MessageDigest> hashes = new LinkedHashMap<>();
      for (Map.Entry<String, String> one : HASHES.entrySet()) {
        hashes.put(one.getKey(), MessageDigest.getInstance(one.getValue()));
        hashes.get(one.getKey()).update(upload.file());
      }
      stands("complete", op, meant.args(), merged(map("size", this.site.size), hashed(hashes)));
    }
    String entity = (String) op.get("entity");
    says(req, meant, merged(entity == null ? upload.record
        : map(PartsUploads.keyOf(entity).field(), "made-" + upload.id), map("title", "finished")),
        Map.of());
  }
}
