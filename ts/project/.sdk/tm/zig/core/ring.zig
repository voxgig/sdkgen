// Values that hold themselves, which the struct library would follow on and on. An
// entity's own copy of one keeps its shape, as nothing here is ever freed. A call's
// copy has a mark where the value meets itself, with no JSON form and no text.

const std = @import("std");
const h = @import("helpers.zig");

const Value = h.Value;

// A value nested deeper is read again by a walk that remembers where it has been.
const RING_DEPTH: usize = 64;

// A function, so nothing a program gives can equal it, which gives itself where
// the struct library calls it.
fn circular(_: h.Allocator) anyerror!Value {
    return MARK;
}

const MARK = Value{ .function = &circular };

pub fn is_mark(val: Value) bool {
    return val == .function and val.function == &circular;
}

/// An entity's own copy of what a program gives.
pub fn own_copy(val: Value) Value {
    if (!suspect(val, RING_DEPTH)) return h.clone(val);
    var walk = Walk.start(false);
    return walk.copy_of(val);
}

/// The value itself, or a copy that ends where it meets itself.
pub fn cut(val: Value) Value {
    if (!suspect(val, RING_DEPTH)) return val;
    var walk = Walk.start(true);
    const ended = walk.copy_of(val);
    return if (0 == walk.marks) val else ended;
}

/// The dotted place where a value first holds itself or has the mark.
pub fn place_of(val: Value) ?[]const u8 {
    if (!suspect(val, RING_DEPTH)) return null;
    var walk = Walk.start(true);
    _ = walk.copy_of(val);
    return if (0 == walk.marks) null else walk.first;
}

// Whether a value is nested deeper than this many levels, or has the mark.
fn suspect(val: Value, levels: usize) bool {
    switch (val) {
        .object => |m| {
            if (0 == levels) return true;
            var it = m.iterator();
            while (it.next()) |kv| {
                if (suspect(kv.value_ptr.*, levels - 1)) return true;
            }
            return false;
        },
        .array => |l| {
            if (0 == levels) return true;
            for (l.data.items) |item| {
                if (suspect(item, levels - 1)) return true;
            }
            return false;
        },
        else => return is_mark(val),
    }
}

// One walk of a value, each part of which it copies once. Where its copy is to end,
// a part still open, or one whose copy has a mark, is given as a mark.
const Walk = struct {
    ends: bool,
    met: std.AutoHashMap(usize, ?Value),
    names: std.ArrayList([]const u8) = .empty,
    marks: usize = 0,
    first: []const u8 = "",

    fn start(ends: bool) Walk {
        return .{ .ends = ends, .met = std.AutoHashMap(usize, ?Value).init(h.A()) };
    }

    fn copy_of(self: *Walk, val: Value) Value {
        const id: usize = switch (val) {
            .object => |m| @intFromPtr(m),
            .array => |l| @intFromPtr(l),
            else => return if (is_mark(val)) self.mark() else h.clone(val),
        };
        if (self.met.get(id)) |made| return made orelse self.mark();

        const before = self.marks;
        const out = if (val == .array) h.olist() else h.omap();
        self.met.put(id, if (self.ends) null else out) catch {};
        switch (val) {
            .object => |m| {
                var it = m.iterator();
                while (it.next()) |kv| {
                    h.setp(out, kv.key_ptr.*, self.member(kv.key_ptr.*, kv.value_ptr.*));
                }
            },
            .array => |l| {
                for (l.data.items, 0..) |item, i| {
                    const name = std.fmt.allocPrint(h.A(), "{d}", .{i}) catch "";
                    out.array.append(self.member(name, item)) catch {};
                }
            },
            else => {},
        }
        if (before == self.marks) self.met.put(id, out) catch {};
        return out;
    }

    fn member(self: *Walk, name: []const u8, val: Value) Value {
        self.names.append(h.A(), name) catch {};
        defer _ = self.names.pop();
        return self.copy_of(val);
    }

    fn mark(self: *Walk) Value {
        if (0 == self.marks) self.first = std.mem.join(h.A(), ".", self.names.items) catch "";
        self.marks += 1;
        return MARK;
    }
};
