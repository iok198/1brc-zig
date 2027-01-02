const std = @import("std");
const Io = std.Io;
const LocationInfo = struct {
    min: f64,
    max: f64,
    total: f64,
    count: usize,
};
const Entry = struct { []const u8, LocationInfo };
const Context = struct {
    pub fn eql(_: @This(), left: Key, right: Key) bool {
        return std.mem.eql(u8, left.loc_name, right.loc_name);
    }

    pub fn hash(_: @This(), key: Key) u64 {
        return key.hash;
    }
};
const Key = struct { loc_name: []const u8, hash: u64 };
const HashMap = std.HashMap(Key, LocationInfo, Context, 80.0);

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    var threaded_io = Io.Threaded.init(alloc, .{});
    defer threaded_io.deinit();
    const io = threaded_io.io();
    var args_iter = init.minimal.args.iterate();
    _ = args_iter.next();
    const measurements = args_iter.next().?;
    const file = try Io.Dir.cwd().openFile(io, measurements, .{ .mode = .read_only });
    defer file.close(io);
    const file_len = try file.length(io);
    var mmap = try file.createMemoryMap(io, .{
        .len = file_len,
        .protection = .{
            .read = true,
            .write = false,
            .execute = false,
        },
    });
    defer mmap.destroy(io);
    var line: []const u8 = mmap.memory;

    const thread_count = try std.Thread.getCpuCount();
    var temperatures = try alloc.alloc(HashMap, thread_count);
    var group = Io.Group.init;
    var begin: usize = 0;
    const chunk_size = line.len / thread_count;
    for (0..thread_count) |i| {
        const chunk_len = std.mem.findScalarLast(u8, line[begin .. chunk_size * (i + 1)], '\n').?;
        temperatures[i] = .init(alloc);
        try temperatures[i].ensureTotalCapacity(10000);
        try group.concurrent(io, calculateChunk, .{ line[begin..][0..chunk_len], &temperatures[i] });
        begin += chunk_len + 1;
    }
    try group.await(io);

    var entries: HashMap = .init(alloc);
    try entries.ensureTotalCapacity(10000);

    for (temperatures) |temp| {
        var iter = temp.iterator();
        blk: while (iter.next()) |entry| {
            const e = entries.getPtr(entry.key_ptr.*) orelse {
                try entries.put(entry.key_ptr.*, .{
                    .max = entry.value_ptr.max,
                    .min = entry.value_ptr.min,
                    .total = entry.value_ptr.total,
                    .count = entry.value_ptr.count,
                });
                continue :blk;
            };

            e.max = @max(e.max, entry.value_ptr.max);
            e.min = @min(e.min, entry.value_ptr.min);
            e.total += entry.value_ptr.total;
            e.count += entry.value_ptr.count;
        }
    }

    var sorted: std.ArrayList(Entry) = try .initCapacity(alloc, entries.count());
    var entries_iter = entries.iterator();

    while (entries_iter.next()) |entry| {
        try sorted.append(alloc, .{ entry.key_ptr.loc_name, entry.value_ptr.* });
    }

    std.mem.sort(Entry, sorted.items, {}, sortEntries);
    var stdout_buffer: [1024]u8 = undefined;
    var stdout = Io.File.stdout();
    defer stdout.close(io);
    var writer = stdout.writer(io, &stdout_buffer);

    try writer.interface.print("{{", .{});
    for (sorted.items, 0..) |entry, i| {
        const key, const stats = entry;
        const denominator: f64 = @floatFromInt(stats.count);
        const avg: f64 = stats.total / denominator;
        if (i != 0) {
            try writer.interface.print(", ", .{});
        }
        try writer.interface.print("{s}={d:.1}/{d:.1}/{d:.1}", .{
            key,
            stats.min,
            avg,
            stats.max,
        });
    }
    try writer.interface.print("}}\n", .{});
    try writer.flush();
}

fn calculateChunk(line: []const u8, entries: *HashMap) Io.Cancelable!void {
    var at: usize = 0;
    while (at < line.len) {
        const semicolon = std.mem.findScalarPos(u8, line, at, ';') orelse break;
        const newline = std.mem.findScalarPos(u8, line, semicolon, '\n') orelse break;
        const place_name = line[at..semicolon];
        const temp = parseFloat(line[semicolon + 1 .. newline]);
        const hash = std.hash.Wyhash.hash(0, place_name);
        const key: Key = .{ .loc_name = place_name, .hash = hash };

        at = newline + 1;
        const entry = entries.getPtr(key) orelse {
            entries.put(key, .{
                .max = temp,
                .min = temp,
                .total = temp,
                .count = 1,
            }) catch return error.Canceled;
            continue;
        };

        entry.count += 1;
        entry.total += temp;
        entry.max = @max(entry.max, temp);
        entry.min = @min(entry.min, temp);
    }
}

fn sortEntries(_: void, left: Entry, right: Entry) bool {
    return std.mem.order(u8, left.@"0", right.@"0") == .lt;
}

fn parseFloat(str: []const u8) f64 {
    const digits: @Vector(3, f64), const sign: f64 = blk: switch (str.len) {
        3 => .{ .{ '0', str[0], str[2] }, 1 },
        4 => {
            if (str[0] == '-') {
                break :blk .{ .{ '0', str[1], str[3] }, -1 };
            } else {
                break :blk .{ .{ str[0], str[1], str[3] }, 1 };
            }
        },
        5 => .{ .{ str[1], str[2], str[4] }, -1 },
        else => unreachable,
    };
    const places: @Vector(3, f64) = .{ 10, 1, 0.1 };
    const filter: @Vector(3, f64) = @splat('0');
    return @reduce(.Add, (digits - filter) * places) * sign;
}

test parseFloat {
    try std.testing.expectEqual(1.0, parseFloat("1.0"));
    try std.testing.expectEqual(23.0, parseFloat("23.0"));
    try std.testing.expectEqual(5.3, parseFloat("5.3"));
    try std.testing.expectEqual(-5.3, parseFloat("-5.3"));
    try std.testing.expectEqual(-23.0, parseFloat("-23.0"));
}
