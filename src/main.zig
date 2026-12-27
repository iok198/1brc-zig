const std = @import("std");
const LocationInfo = struct {
    min: f64,
    max: f64,
    total: f64,
    count: f64,
};
const SortedEntry = struct { *[]const u8, *LocationInfo };

pub fn main(init: std.process.Init) !void {
    const alloc = init.arena.allocator();
    const io = init.io;
    var args_iter = init.minimal.args.iterate();
    _ = args_iter.next();
    const measurements = args_iter.next().?;
    const file = try std.Io.Dir.cwd().openFile(io, measurements, .{});
    defer file.close(io);
    var entries: std.StringHashMap(LocationInfo) = .init(alloc);
    var buffer: [1024]u8 = undefined;
    var reader = file.reader(io, &buffer);

    while (true) {
        const line = try reader.interface.takeDelimiter('\n') orelse break;
        var split_iter = std.mem.splitScalar(u8, line, ';');
        const place_name = split_iter.next().?;
        const temp = try std.fmt.parseFloat(f64, split_iter.next().?);
        const entry = entries.getPtr(place_name) orelse {
            try entries.put(try alloc.dupe(u8, place_name), .{
                .max = temp,
                .min = temp,
                .total = temp,
                .count = 1,
            });
            continue;
        };

        entry.count += 1;
        entry.total += temp;
        entry.max = @max(entry.max, temp);
        entry.min = @min(entry.min, temp);
    }

    var sorted: std.ArrayList(SortedEntry) = try .initCapacity(alloc, entries.count());
    var entries_iter = entries.iterator();

    while (entries_iter.next()) |entry| {
        try sorted.append(alloc, .{ entry.key_ptr, entry.value_ptr });
    }

    std.mem.sort(SortedEntry, sorted.items, {}, sortEntries);

    for (sorted.items) |entry| {
        const key = entry.@"0".*;
        const stats = entry.@"1";
        std.debug.print("{s};{d};{d};{d}\n", .{
            key,
            stats.min,
            stats.total / stats.count,
            stats.max,
        });
    }
}

fn sortEntries(_: void, left: SortedEntry, right: SortedEntry) bool {
    return std.mem.order(u8, left.@"0".*, right.@"0".*) == .lt;
}
