package JAVAPACKAGE.feature.binary.plugin.session_parts;

import java.io.ByteArrayOutputStream;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.stream.Stream;

import JAVAPACKAGE.core.BinaryMock;
import JAVAPACKAGE.core.Context;
import JAVAPACKAGE.core.Heard;
import JAVAPACKAGE.feature.binary.BinarySession;
import JAVAPACKAGE.utility.Param;
import JAVAPACKAGE.utility.Plain;
import JAVAPACKAGE.utility.struct.Struct;

/** The far end of uploads in parts, as the mock of test mode stands for it. */
@SuppressWarnings({"unchecked"})
final class PartsFar implements BinaryMock.PartsFar {

  static final PartsFar FAR = new PartsFar();

  // How large the parts are of an upload whose create says nothing of it.
  private static final long PART_SIZE = 8388608;

  private PartsFar() {}

  // What the way says of its call, with what the mock has of the upload. A part has no
  // bytes while only its link has been asked for.
  private record Upload(Heard.Of of, String at, Map<String, Object> record,
      Map<String, Object> session, List<Map<String, Object>> parts) {
    Map<String, Object> op(String role) {
      return map(this.session.get(role));
    }

    Map<String, Object> part() {
      Map<String, Object> part = this.of.index() < this.parts.size()
          ? this.parts.get(this.of.index()) : null;
      return part == null ? Map.of() : part;
    }

    void put(Map<String, Object> part) {
      while (this.parts.size() <= this.of.index()) {
        this.parts.add(null);
      }
      this.parts.set(this.of.index(), part);
    }

    List<Map<String, Object>> there() {
      return this.parts.stream().limit(this.of.count())
          .filter((part) -> part != null && part.get("data") != null).toList();
    }
  }

  private static Map<String, Object> map(Object value) {
    return value instanceof Map ? (Map<String, Object>) value : Map.of();
  }

  private static Map<String, Object> fact(Context ctx, String entity) {
    return map(Struct.getpath(ctx.config, List.of("entity", entity)));
  }

  // An entity's key: the `name` in a match, or the `field` in a record.
  private static String idOf(Map<String, Object> fact, String as) {
    Object name = map(fact.get("id")).get(as);
    return name instanceof String ? (String) name : "id";
  }

  private static String uploadKey(String entity, Object key) {
    return entity + "\0" + Plain.wireText(key);
  }

  // None where the upload has ended, or its record is gone.
  private static Upload uploadOf(BinaryMock mock, Context ctx, Heard.Of of) {
    Map<String, Object> fact = fact(ctx, of.entity());
    String at = uploadKey(of.entity(), of.key());
    String field = idOf(fact, "field");
    Map<String, Object> record = mock.records(of.entity()).values().stream().map(PartsFar::map)
        .filter((one) -> Plain.wireText(of.key()).equals(Plain.wireText(one.get(field))))
        .findFirst().orElse(null);
    if (!mock.parts().containsKey(at)) {
      mock.parts().put(at, new ArrayList<>());
    }
    List<Map<String, Object>> parts = mock.parts().get(at);
    return record == null || parts == null ? null
        : new Upload(of, at, record, map(fact.get("session")), parts);
  }

  // The paths that an operation, or an entry of a list, takes its values from.
  private static List<String> pathsIn(Object texts) {
    return (texts instanceof String ? Stream.of(texts) : map(texts).values().stream())
        .map(String::valueOf).filter((path) -> !path.contains("{")).toList();
  }

  // Puts a value at each of these paths where the record has none, as the API would.
  private static void fill(Map<String, Object> record, List<String> paths, Object value) {
    for (String path : paths) {
      if (!path.startsWith(BinarySession.HEADER)
          && BinarySession.valueAt(path, record, null) == null) {
        Struct.setpath(record, path,
            value == null ? Plain.wireText(record.get("id")) + "-" + path : value);
      }
    }
  }

  // The record of another entity that an upload's own names, else the first there is.
  private static Map<String, Object> beside(BinaryMock mock, String entity,
      Map<String, Object> record) {
    Map<String, Object> all = mock.records(entity);
    Object named = all.get(Plain.wireText(record.get(entity + "_id")));
    Object found = named != null ? named
        : all.keySet().stream().sorted().findFirst().map(all::get).orElse(null);
    return found == null ? null : map(found);
  }

  // Answers a call of the way's. Any other is the mock's to answer.
  @Override
  public BinaryMock.Told answer(BinaryMock mock, Context ctx, Map<String, Object> fetchdef,
      byte[] body) {
    Heard.Of of = ctx.ctrl.heard == null ? null : ctx.ctrl.heard.of;
    if (of == null) {
      ended(mock, ctx);
      return null;
    }
    Upload upload = uploadOf(mock, ctx, of);
    if (upload == null) {
      return new BinaryMock.Told(mock.respond(ctx, 404, null, Map.of("statusText", "Not found")));
    }
    switch (of.role()) {
      case "part": return part(mock, ctx, upload, fetchdef, body);
      case "complete": return new BinaryMock.Told(complete(mock, ctx, upload));
      case "held": return new BinaryMock.Told(mock.respond(ctx, 200,
          new ArrayList<>(upload.there().stream().map((part) -> part.get("record")).toList()), null));
      default: return null;
    }
  }

  // The call with which the model gives an upload up is the caller's own.
  private static void ended(BinaryMock mock, Context ctx) {
    Map<String, Object> fact = fact(ctx, ctx.op.entity);
    Map<String, Object> abort = map(map(fact.get("session")).get("abort"));
    Object action = map(Struct.getprop(ctx.point, "select", null)).get("$action");
    if (ctx.op.name.equals(abort.get("op")) && abort.get("entity") == null
        && String.valueOf(action).equals(String.valueOf(abort.get("action")))) {
      mock.parts().put(uploadKey(ctx.op.entity,
          Param.paramValue(ctx, ctx.point, idOf(fact, "name"))), null);
    }
  }

  // An upload begins with its record, which has what its operations take from it.
  @Override
  public void opened(BinaryMock mock, Context ctx, Map<String, Object> record) {
    Map<String, Object> fact = fact(ctx, ctx.op.entity);
    Map<String, Object> session = map(fact.get("session"));
    if (!BinarySession.PARTS.equals(session.get("dialect"))
        || map(Struct.getprop(ctx.point, "select", null)).get("$action") != null) {
      return;
    }
    mock.parts().remove(uploadKey(ctx.op.entity, record.get(idOf(fact, "field"))));
    for (String role : List.of("part", "complete", "abort", "held")) {
      fill(record, pathsIn(map(session.get(role)).get("fields")), null);
    }
    Map<String, Object> size = map(session.get("size"));
    long most = size.get("max") instanceof Number ? ((Number) size.get("max")).longValue() : PART_SIZE;
    fill(record, size.get("part") instanceof String ? pathsIn(size.get("part")) : List.of(),
        Math.min(most, PART_SIZE));
  }

  private static BinaryMock.Told part(BinaryMock mock, Context ctx, Upload upload,
      Map<String, Object> fetchdef, byte[] body) {
    Map<String, Object> stated = upload.op("part");
    Map<String, Object> bytes = map(stated.get("bytes"));
    boolean link = "link".equals(bytes.get("kind"));
    if (!link && body == null) {
      return new BinaryMock.Told(null);
    }
    long first = stated.get("first") instanceof Number ? ((Number) stated.get("first")).longValue() : 1;
    long number = first + upload.of().index();
    Map<String, Object> told = new LinkedHashMap<>();
    if (upload.op("complete").isEmpty() && stated.get("entity") == null) {
      told.putAll((Map<String, Object>) Struct.clone(upload.record()));
    }
    else {
      told.put("id", Plain.wireText(upload.record().get("id")) + "-" + number);
    }
    fill(told, pathsIn(upload.op("complete").get("item")), null);
    Map<String, Object> held = new LinkedHashMap<>(Map.of("number", number));
    held.putAll(told);
    upload.put(new LinkedHashMap<>(Map.of("record", held)));
    Map<String, Object> headers = link ? mock.linked(ctx, told)
        : keep(mock, upload, mock.sent(fetchdef, body, (String) bytes.get("field")));
    return new BinaryMock.Told(mock.respond(ctx, 200, told, Map.of("headers", headers)));
  }

  // Takes the bytes of a part at its link. Null where they are of no part.
  @Override
  public Map<String, Object> takes(BinaryMock mock, Context ctx, BinaryMock.File sent) {
    if (ctx.ctrl.heard == null || ctx.ctrl.heard.of == null) {
      return null;
    }
    Upload upload = uploadOf(mock, ctx, ctx.ctrl.heard.of);
    return upload == null ? Map.of() : keep(mock, upload, sent);
  }

  // The last part ends an upload that no operation completes.
  private static Map<String, Object> keep(BinaryMock mock, Upload upload, BinaryMock.File sent) {
    Map<String, Object> headers = new LinkedHashMap<>();
    for (String path : pathsIn(upload.op("complete").get("item"))) {
      if (path.startsWith(BinarySession.HEADER)) {
        headers.put(path.substring(BinarySession.HEADER.length()).toLowerCase(Locale.ROOT),
            sent.etag());
      }
    }
    Map<String, Object> record = new LinkedHashMap<>(map(upload.part().get("record")));
    record.putAll(headers);
    upload.put(new LinkedHashMap<>(Map.of("data", sent.data(), "record", record)));
    long count = upload.of().count();
    if (upload.op("complete").isEmpty() && upload.of().index() + 1 == count
        && count == upload.there().size()) {
      join(mock, upload);
      mock.parts().remove(upload.at());
    }
    return headers;
  }

  private static Map<String, Object> complete(BinaryMock mock, Context ctx, Upload upload) {
    Object entity = upload.op("complete").get("entity");
    int has = upload.there().size();
    long count = upload.of().count();
    Map<String, Object> made = entity == null ? upload.record()
        : beside(mock, (String) entity, upload.record());
    if (has < count || made == null) {
      return mock.respond(ctx, 400, null, Map.of("statusText", has < count
          ? "The upload has " + has + " of its " + count + " parts"
          : "The mock has no " + entity + " for the upload to go to"));
    }
    join(mock, upload);
    mock.parts().put(upload.at(), null);
    return mock.respond(ctx, 200, Struct.clone(made), null);
  }

  private static void join(BinaryMock mock, Upload upload) {
    Map<String, Object> slot = upload.op("slot");
    String entity = upload.of().entity();
    String to = slot.get("entity") == null ? entity : (String) slot.get("entity");
    Map<String, Object> made = to.equals(entity) ? upload.record()
        : beside(mock, to, upload.record());
    if (slot.isEmpty() || made == null) {
      return;
    }
    ByteArrayOutputStream file = new ByteArrayOutputStream();
    upload.there().forEach((part) -> file.writeBytes((byte[]) part.get("data")));
    mock.store(to, made.get("id"), slot.get("action") == null ? "" : (String) slot.get("action"),
        file.toByteArray());
  }
}
