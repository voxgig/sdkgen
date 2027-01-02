// The shared cases of a file that an entity sends in numbered parts. Each runs on every
// upload of this SDK that it is for, with what it states in place of the model's facts.

using Xunit;
using Xunit.Abstractions;

using ProjectNameSdk.Feature;

using static ProjectNameSdk.Test.CorpusCase;

namespace ProjectNameSdk.Test;

public class PartsCorpus
{
    private readonly ITestOutputHelper _out;

    public PartsCorpus(ITestOutputHelper output) => _out = output;

    private void Line(string line)
    {
        Console.WriteLine(line);
        _out.WriteLine(line);
    }

    private sealed class World : PartsApi
    {
        public World(Dictionary<string, object?> held, string entity) : base(held, entity)
        {
        }

        private ProjectNameEntityBase Fresh() => (ProjectNameEntityBase)Accessor[Entity].Invoke(Client, new object?[] { null })!;

        // A new client's entity stands for the upload that there is.
        protected override void Begin()
        {
            Ent = Fresh();
            if (Record != null)
            {
                Ent.Data(Merged(Opening, Record));
            }
        }

        // In test mode a mock holds records of each entity that an upload's file can go to.
        protected override Dictionary<string, object?> Mocked(Dictionary<string, object?> options)
        {
            var made = Merged(options);
            made.Remove("empty", out var empty);
            var others = new[] { Complete, MapOf(FactsOf(Entity), "slot") }.Select(op => op.GetValueOrDefault("entity"))
                .OfType<string>().Where(_ => empty is not true).Distinct();
            made["entity"] = others.ToDictionary(name => name, _ => (object?)Map(("p1", Map()), ("p2", Map())));
            return made;
        }

        private Dictionary<string, object?> Named(List<object?> names) =>
            Opening.Where(one => names.Contains(one.Key)).ToDictionary(one => one.Key, one => one.Value);

        protected override object? Call(Dictionary<string, object?> step, Dictionary<string, object?> ctrl)
        {
            var (key, give) = (KeyOf(Entity).Name, step.GetValueOrDefault("give"));
            Before = null;
            if ("open".Equals(step["do"]))
            {
                Record = null;
                Ent!.Create((Dictionary<string, object?>)Changed(Opening, give ?? Map())!, ctrl);
                Record ??= (Dictionary<string, object?>)Ent.Data()!;
                Records[Written(Record[Field])] = Record;
                return null;
            }
            // A step can name another upload, by what it loads or by its match.
            if (Merged(give, step.GetValueOrDefault("match")).GetValueOrDefault(key) is { } other)
            {
                Record = Merged(Records.GetValueOrDefault(Written(other)), Map((Field, other)));
            }
            switch (step["do"])
            {
                case "load":
                    Ent!.Load(Merged(Named(ArgumentsFor(Entity, "load")), Map((key, Record![Field])), give), ctrl);
                    return null;
                case "give up":
                    var abort = MapOf(FactsOf(Entity), "abort");
                    Operate(Ent!, (string)abort["op"]!, Merged(Named(ListOf(abort.GetValueOrDefault("args"))),
                        abort.GetValueOrDefault("action") is { } action ? Map(("$action", action)) : null), ctrl);
                    return null;
                case "abort":
                    BinarySource.Abort(Client!, Last, ctrl);
                    return null;
                default:
                    return Send(step, ctrl);
            }
        }

        private object? Send(Dictionary<string, object?> step, Dictionary<string, object?> ctrl)
        {
            if (step.GetValueOrDefault("token") is { } token)
            {
                Ent = (ProjectNameEntityBase)((IBinarySession)Fresh()).Resume(Changed(Last, token));
            }
            if (step.GetValueOrDefault("match") is { } match)
            {
                Ent!.Match(Merged(Opening, Ent.Match(), match));
            }
            if (step.GetValueOrDefault("data") is { } data)
            {
                Ent!.Data(Changed(Ent.Data(), data));
            }
            var file = MapOf(Case, "file");
            file["parts"] = step.GetValueOrDefault("parts") ?? file["parts"];
            Wire = Wire.Cast<Dictionary<string, object?>>().SelectMany(Legs).ToList<object?>();
            var held = Ent!.Data();
            var source = MapOf(step, "source");
            object given = BytesOf(Case, Merged(Map(("from", 0), ("size", file["size"])), source));
            if (source.GetValueOrDefault("name") is string name)
            {
                given = BinarySource.Bytes((byte[])given, name, source.GetValueOrDefault("type") as string);
            }
            var opts = step.GetValueOrDefault("opts") as Dictionary<string, object?>;
            // The entity's own method names the class of what completes the file, which a
            // case can take away.
            var answer = 0 == Complete.Count
                ? Client!._binary!.Session(Ent, new BinarySessionDef("parts")).Send(given, opts, ctrl)
                : ((IBinarySession)Ent).Send(given, opts, ctrl);
            Before = held;
            return answer;
        }

        // A link is asked for each part before its bytes go, and nothing completes an upload
        // that its last part ends.
        private IEnumerable<Dictionary<string, object?>> Legs(Dictionary<string, object?> one)
        {
            var req = MapOf(one, "req");
            var op = req["op"];
            var linked = "link".Equals(MapOf(Part, "bytes")["kind"]);
            var leg = Merged(one, Map(("req", Map(("op", "leg"), ("part", req.GetValueOrDefault("part")),
                ("headers", Map(("content-type", "#ANY")))))));
            return op switch
            {
                "complete" when 0 == Complete.Count => Array.Empty<Dictionary<string, object?>>(),
                "leg" => new[] { leg },
                "part" when linked => new[] { Map(("req", Merged(req, Map(("op", "ask")))), ("res", Map())), leg },
                "ask" when !linked => new[] { Merged(one, Map(("req", Merged(req, Map(("op", "part")))))) },
                _ => new[] { one },
            };
        }

        protected override Dictionary<string, object?>? Token() => ((IBinarySession)Ent!).Token();

        // What Send() leaves: the token, the entity that it answers, and in test mode the file.
        protected override List<string> Outcome(Dictionary<string, object?> told, object? got, Dictionary<string, object?>? token)
        {
            var wrong = Differs(token, told.GetValueOrDefault("token", Unsaid), "the token");
            void Is(string what, object? value, object? want)
            {
                if (!Same(value, want))
                {
                    wrong.Add(what + " is " + Text(value) + ", not " + Text(want));
                }
            }
            if (Member(told.GetValueOrDefault("token"), "offset") != null && 0 < Entries.Count)
            {
                var went = Enumerable.Range(0, Parts.Count).Count(n => 0 == Count(MapOf(Case, "file")["size"]) ||
                    Count(ValuesOf(n)["offset"]) < Count(token!["offset"]));
                Is("what the token lists", token!.GetValueOrDefault("parts"),
                    !Complete.ContainsKey("list") || 0 == went ? null : Entries.Take(went).ToList());
            }
            if (Before != null)
            {
                Answer(Is, (ProjectNameEntityBase)got!, told.GetValueOrDefault("made"));
            }
            if (told.TryGetValue("slot", out var slot))
            {
                var at = MapOf(FactsOf(Entity), "slot");
                var want = Merged(slot);
                var of = at.GetValueOrDefault("entity") as string ?? Entity;
                want.Remove("id", out var id);
                id ??= of == Entity ? Member(Ent!.Data(), Field) : "p1";
                var slots = Client!.Features.OfType<TestFeature>().First().Slots();
                var file = MapOf(MapOf(slots, of), Written(id)).GetValueOrDefault(Written(at.GetValueOrDefault("action")));
                Is("the file in the slot", file != null, slot != null);
                wrong.AddRange(Differs(file, want, "the file in the slot"));
            }
            return wrong;
        }

        private void Answer(Action<string, object?, object?> check, ProjectNameEntityBase got, object? named)
        {
            var other = Complete.GetValueOrDefault("entity") as string;
            var file = (Dictionary<string, object?>)got.Data()!;
            // The entity keeps its record where nothing that it sends answers one.
            var own = 0 == Complete.Count && Part.ContainsKey("entity") ? Before
                : Records.GetValueOrDefault(Written(file.GetValueOrDefault(Field)));
            if (other == null)
            {
                check("what Send() answers", ReferenceEquals(got, Ent), true);
            }
            else
            {
                check("the entity that Send() answers", got.GetName(), other);
                check("the record of the upload", Ent!.Data(), Before);
            }
            if (named != null)
            {
                check("the record of the file", file.GetValueOrDefault(KeyOf(other ?? Entity).Field), named);
            }
            else
            {
                check("the record of the file", file, Made ?? (other == null ? own : file));
            }
        }
    }

    private static string? Missing(Dictionary<string, object?> held) => CorpusSupport.LacksOf(held, "session-parts") ??
        (0 == PartsUploads.UploadsFor(held).Count ? "an upload like " + Text(MapOf(held, "upload")) : null);

    private static List<string> RunCase(Dictionary<string, object?> raw) =>
        PartsUploads.UploadsFor(raw).SelectMany(entity => PartsUploads.Stating(entity, raw, () =>
        {
            var held = (Dictionary<string, object?>)FilledIn(raw, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
                (word, n) => PartsUploads.WordOf(entity, word, n))!;
            held["origin"] = Origins;
            return new World(held, entity).RunSteps().Select(what => what + " (" + entity + ")").ToList();
        })).ToList();

    [Fact]
    public void Section() => CorpusSupport.RunSection("parts", Line, Missing, RunCase);
}
