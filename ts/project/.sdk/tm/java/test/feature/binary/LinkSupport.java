package JAVAPACKAGE.sdktest;

// What the suites of a file that goes by a link share.

import java.lang.reflect.Constructor;
import java.net.URI;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.function.Supplier;

import JAVAPACKAGE.core.ProjectNameSDK;
import JAVAPACKAGE.core.SdkEntity;

@SuppressWarnings({"unchecked"})
final class LinkSupport {

  private LinkSupport() {}

  /**
   * How a slot's link is come by is its kind: an action hands one out at each
   * call, a load answers the record that states one, and what a create or an
   * update answered is the only record that will. `complete` is the operation
   * that ends a write, as the model states it.
   */
  record LinkSlot(BinaryTest.Slot at, String way, String kind, Map<String, Object> complete,
      int rank) {

    String entity() {
      return this.at.entity();
    }

    String slot() {
      return this.at.slot();
    }

    String op() {
      return this.at.op();
    }

    Map<String, Object> point() {
      return this.at.point();
    }

    @Override
    public String toString() {
      return entity() + "." + op() + ("".equals(slot()) ? "" : ":" + slot());
    }
  }

  // The slots, as the generator makes them: each link a point states, by its slot
  // and direction, an action's first, then a plain load's, then a plain create's.
  // One that opens an upload session of `sessions` comes after any to the file.
  static List<LinkSlot> linkSlots(List<String> sessions) {
    List<LinkSlot> out = new ArrayList<>();
    BinaryTest.accessors().forEach((entity, accessor) -> {
      List<LinkSlot> found = new ArrayList<>();
      for (String op : List.of("load", "list", "create", "update", "patch", "remove")) {
        for (Map<String, Object> point : BinaryTest.points(entity, op)) {
          boolean plain = "".equals(BinaryTest.slotName(point));
          String kind = !plain ? "action" : "load".equals(op) ? "load" : "record";
          int rank = !plain ? 0 : "load".equals(op) ? 1 : "create".equals(op) ? 2 : 3;
          for (Object one : CorpusCase.list(point.get("links"))) {
            Map<String, Object> link = (Map<String, Object>) one;
            Object session = link.get("session");
            if (session == null || ("write".equals(link.get("dir")) && sessions.contains(session))) {
              found.add(new LinkSlot(new BinaryTest.Slot(entity, accessor,
                  String.valueOf(link.get("slot")), op, point), String.valueOf(link.get("dir")),
                  kind, (Map<String, Object>) link.get("complete"),
                  rank + (session == null ? 0 : 4)));
            }
          }
        }
      }
      found.sort(Comparator.comparingInt(LinkSlot::rank));
      for (LinkSlot one : found) {
        if (out.stream().noneMatch((held) -> held.entity().equals(one.entity())
            && held.slot().equals(one.slot()) && held.way().equals(one.way()))) {
          out.add(one);
        }
      }
    });
    return out;
  }

  // Whether a link can take a file of the slot in place of the slot's own operation.
  static boolean linked(BinaryTest.Slot at) {
    return List.of("load", "list", "create", "update", "patch", "remove").stream()
        .flatMap((op) -> BinaryTest.points(at.entity(), op).stream())
        .flatMap((point) -> CorpusCase.list(point.get("links")).stream())
        .anyMatch((link) -> "write".equals(CorpusCase.member(link, "dir"))
            && at.slot().equals(CorpusCase.member(link, "slot")));
  }

  // The operations that move the slot's bytes themselves.
  static List<String> directOps(LinkSlot ref) {
    boolean reads = "read".equals(ref.way());
    return (reads ? List.of("load") : List.of("create", "update", "patch")).stream()
        .filter((op) -> BinaryTest.points(ref.entity(), op).stream().anyMatch((point) ->
            BinaryTest.rawBinary(BinaryTest.mapOf(point, reads ? "response" : "body"))
                && ref.slot().equals(BinaryTest.slotName(point)))).toList();
  }

  // Runs with the slot's links stated as `facts`, in place of the model's.
  static <T> T stating(LinkSlot ref, List<Object> facts, Supplier<T> run) {
    Map<String, Object> entity = (Map<String, Object>)
        BinaryTest.mapOf(BinaryTest.config(), "entity").get(ref.entity());
    Object links = ref.point().get("links");
    Object paths = entity.get("links");
    List<Object> stated = new ArrayList<>(CorpusCase.list(paths));
    facts.forEach((fact) -> stated.add(CorpusCase.member(fact, "url")));
    ref.point().put("links", facts);
    entity.put("links", stated);
    try {
      return run.get();
    }
    finally {
      ref.point().put("links", links);
      entity.put("links", paths);
    }
  }

  // What the words of a case stand for: `#FAR` for an origin and `#FARHOST` for its host,
  // `#SLOTOP` for the key of the slot's own operation, `#LINKOP` for that of the one that
  // hands its link out, and `#ENDOP` for that of the one that completes a write.
  static Map<String, String> wordsOf(LinkSlot ref, Map<String, Object> origin) {
    Map<String, String> words = new LinkedHashMap<>();
    origin.forEach((name, url) -> {
      words.put(name.toUpperCase(Locale.ROOT), String.valueOf(url));
      words.put(name.toUpperCase(Locale.ROOT) + "HOST", URI.create((String) url).getHost());
    });
    String writes = List.of("create", "update", "patch").contains(ref.op()) ? ref.op() : "update";
    words.put("SLOTOP", key(ref, "read".equals(ref.way()) ? "load" : writes, ref.slot()));
    words.put("LINKOP", key(ref, ref.op(), BinaryTest.slotName(ref.point())));
    words.put("ENDOP", key(ref, CorpusCase.member(ref.complete(), "op"), CorpusCase.member(ref.complete(), "action")));
    return words;
  }

  private static String key(LinkSlot ref, Object op, Object action) {
    return ref.entity() + "." + op + (action == null || "".equals(action) ? "" : ":" + action);
  }

  // The slot's handle, by its link alone but where an operation moves as many bytes as
  // `direct` itself, or any number where that is none. An SDK whose model has no slot ships no handle, so the classes of it
  // are those of one that the entity makes.
  static Object handle(ProjectNameSDK client, SdkEntity ent, LinkSlot ref, List<Object> ways,
      Object session, Object direct) throws Exception {
    Object made = "".equals(ref.slot()) ? BinaryTest.call(ent, "binary", new Class<?>[] {})
        : BinaryTest.call(ent, "binary", new Class<?>[] {String.class}, ref.slot());
    Object link = create(made, "LinkDef", ref.op(), BinaryTest.slotName(ref.point()),
        session == null ? null : List.of(session));
    Map<String, Object> links = new LinkedHashMap<>();
    ways.forEach((way) -> links.put(String.valueOf(way), link));
    boolean reads = "read".equals(ref.way());
    String op = direct == null ? null : directOps(ref).get(0);
    Object def = create(made, "SlotDef", ref.slot(), reads ? op : null, reads ? null : op,
        direct instanceof Number ? (Object) CorpusCase.count(direct) : null, links);
    return create(made, "BinaryHandle", ent, client.getUtility().makeContext.apply(
        CorpusCase.map("entity", ent), client.getRootCtx()), Map.of(ref.slot(), def), ref.slot());
  }

  private static Object create(Object made, String type, Object... args) throws Exception {
    for (Constructor<?> one : Class.forName(
        made.getClass().getDeclaringClass().getName() + "$" + type).getConstructors()) {
      if (one.getParameterCount() == args.length) {
        return one.newInstance(args);
      }
    }
    throw new IllegalStateException("no such constructor of " + type);
  }
}
