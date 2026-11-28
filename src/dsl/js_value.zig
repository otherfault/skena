const qjs = @import("qjs");

/// QuickJS hanya merefcount tag negatif (lihat `JS_VALUE_HAS_REF_COUNT` di quickjs.h).
/// Memakai pengecekan `tag >= 0` akan membocorkan object/string dan memanggil
/// JS_FreeValue pada primitif yang tidak punya refcount.
pub fn hasRefCount(val: qjs.JSValue) bool {
    const tag: i32 = @truncate(val.tag);
    return @as(u32, @bitCast(tag)) >= @as(u32, @bitCast(@as(i32, qjs.JS_TAG_FIRST)));
}

/// Aman dipanggil untuk semua JSValue: primitif diabaikan, object/string di-free.
pub fn free(c: ?*qjs.JSContext, val: qjs.JSValue) void {
    if (c) |cx| {
        if (hasRefCount(val)) qjs.JS_FreeValue(cx, val);
    }
}

/// Bebaskan nilai yang disimpan di slot lalu kosongkan slot tersebut.
pub fn freeSlot(c: ?*qjs.JSContext, slot: *?qjs.JSValue) void {
    if (slot.*) |val| {
        free(c, val);
        slot.* = null;
    }
}
