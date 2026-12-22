target triple = "dagger64-unknown-elf"
; ABI v1: stack slots >= 8, aggregate packing <= 16B, sret > 16B,
; byval on both sides of 16B.
define i64 @sum10(i64 %a0, i64 %a1, i64 %a2, i64 %a3, i64 %a4,
                  i64 %a5, i64 %a6, i64 %a7, i64 %a8, i64 %a9) {
entry:
  %s1 = add i64 %a0, %a1
  %s2 = add i64 %s1, %a2
  %s3 = add i64 %s2, %a3
  %s4 = add i64 %s3, %a4
  %s5 = add i64 %s4, %a5
  %s6 = add i64 %s5, %a6
  %s7 = add i64 %s6, %a7
  %s8 = add i64 %s7, %a8
  %s9 = add i64 %s8, %a9
  ret i64 %s9
}
define i64 @pair({i32, i32} %p) {
entry:
  %x = extractvalue {i32, i32} %p, 0
  %y = extractvalue {i32, i32} %p, 1
  %s = add i32 %x, %y
  %r = sext i32 %s to i64
  ret i64 %r
}
define {i64, i64} @mkpair(i64 %a) {
entry:
  %b = add i64 %a, 1
  %p0 = insertvalue {i64, i64} undef, i64 %a, 0
  %p1 = insertvalue {i64, i64} %p0, i64 %b, 1
  ret {i64, i64} %p1
}
define {i64, i64, i64} @mktriple(i64 %a) {
entry:
  %b = add i64 %a, 1
  %c = add i64 %a, 2
  %p0 = insertvalue {i64, i64, i64} undef, i64 %a, 0
  %p1 = insertvalue {i64, i64, i64} %p0, i64 %b, 1
  %p2 = insertvalue {i64, i64, i64} %p1, i64 %c, 2
  ret {i64, i64, i64} %p2
}
%struct.Small = type { i64, i32 }
%struct.Big = type { i64, i64, i64 }
define i64 @byval_small(ptr byval(%struct.Small) %p) {
entry:
  %a = load i64, ptr %p
  %bptr = getelementptr %struct.Small, ptr %p, i64 0, i32 1
  %b = load i32, ptr %bptr
  %be = sext i32 %b to i64
  %s = add i64 %a, %be
  ret i64 %s
}
define i64 @byval_big(ptr byval(%struct.Big) %p) {
entry:
  %a = load i64, ptr %p
  %bptr = getelementptr %struct.Big, ptr %p, i64 0, i32 2
  %b = load i64, ptr %bptr
  %s = add i64 %a, %b
  ret i64 %s
}
@small = global %struct.Small { i64 30, i32 12 }
@big = global %struct.Big { i64 20, i64 0, i64 22 }
define i64 @main() {
entry:
  %s = call i64 @sum10(i64 1, i64 2, i64 3, i64 4, i64 5,
                       i64 6, i64 7, i64 8, i64 9, i64 10)
  %sok = icmp eq i64 %s, 55
  br i1 %sok, label %c2, label %fail1
fail1:
  ret i64 1
c2:
  %p = call i64 @pair({i32, i32} { i32 20, i32 22 })
  %pok = icmp eq i64 %p, 42
  br i1 %pok, label %c3, label %fail2
fail2:
  ret i64 2
c3:
  %pr = call {i64, i64} @mkpair(i64 41)
  %px = extractvalue {i64, i64} %pr, 0
  %py = extractvalue {i64, i64} %pr, 1
  %psum = add i64 %px, %py
  %psok = icmp eq i64 %psum, 83
  br i1 %psok, label %c4, label %fail3
fail3:
  ret i64 3
c4:
  %tr = call {i64, i64, i64} @mktriple(i64 10)
  %tx = extractvalue {i64, i64, i64} %tr, 0
  %ty = extractvalue {i64, i64, i64} %tr, 1
  %tz = extractvalue {i64, i64, i64} %tr, 2
  %ts1 = add i64 %tx, %ty
  %ts2 = add i64 %ts1, %tz
  %tsok = icmp eq i64 %ts2, 33
  br i1 %tsok, label %c5, label %fail4
fail4:
  ret i64 4
c5:
  %bs = call i64 @byval_small(ptr byval(%struct.Small) @small)
  %bsok = icmp eq i64 %bs, 42
  br i1 %bsok, label %c6, label %fail5
fail5:
  ret i64 5
c6:
  %bb = call i64 @byval_big(ptr byval(%struct.Big) @big)
  %bbok = icmp eq i64 %bb, 42
  br i1 %bbok, label %pass, label %fail6
fail6:
  ret i64 6
pass:
  ret i64 0
}
