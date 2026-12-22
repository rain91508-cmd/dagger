target triple = "dagger64-unknown-elf"
; Integer core: widths, div/rem, shifts, icmp, select, extensions.
; Returns 0 on pass, else the failing check number.
define i64 @main() {
entry:
  %a = add i32 40, 2
  %aok = icmp eq i32 %a, 42
  br i1 %aok, label %c2, label %fail1
fail1:
  ret i64 1
c2:
  %b = mul i16 -7, 6
  %bok = icmp eq i16 %b, -42
  br i1 %bok, label %c3, label %fail2
fail2:
  ret i64 2
c3:
  %c = sdiv i64 -100, 7
  %d = srem i64 -100, 7
  %cok = icmp eq i64 %c, -14
  %dok = icmp eq i64 %d, -2
  %cd = and i1 %cok, %dok
  br i1 %cd, label %c4, label %fail3
fail3:
  ret i64 3
c4:
  %e = udiv i32 4294967295, 3
  %eok = icmp eq i32 %e, 1431655765
  br i1 %eok, label %c5, label %fail4
fail4:
  ret i64 4
c5:
  %f = shl i64 1, 63
  %g = ashr i64 %f, 63
  %gok = icmp eq i64 %g, -1
  br i1 %gok, label %c6, label %fail5
fail5:
  ret i64 5
c6:
  %h = lshr i32 -2147483648, 31
  %hok = icmp eq i32 %h, 1
  br i1 %hok, label %c7, label %fail6
fail6:
  ret i64 6
c7:
  %i = sext i8 -5 to i64
  %j = zext i8 -5 to i64
  %iok = icmp eq i64 %i, -5
  %jok = icmp eq i64 %j, 251
  %ij = and i1 %iok, %jok
  br i1 %ij, label %c8, label %fail7
fail7:
  ret i64 7
c8:
  %k = trunc i64 305419896 to i16
  %kok = icmp eq i16 %k, 22136
  br i1 %kok, label %c9, label %fail8
fail8:
  ret i64 8
c9:
  %cmp = icmp ult i64 -1, 1
  %sel = select i1 %cmp, i64 111, i64 222
  %selok = icmp eq i64 %sel, 222
  br i1 %selok, label %c10, label %fail9
fail9:
  ret i64 9
c10:
  %x = xor i64 81985529216486895, -1
  %y = and i64 %x, 255
  %yok = icmp eq i64 %y, 16
  br i1 %yok, label %c11, label %fail10
fail10:
  ret i64 10
c11:
  ; div by zero: quotient all-ones, remainder = dividend (RISC-V semantics)
  %z1 = sdiv i64 77, 0
  %z2 = srem i64 77, 0
  %zok1 = icmp eq i64 %z1, -1
  %zok2 = icmp eq i64 %z2, 77
  %zok = and i1 %zok1, %zok2
  br i1 %zok, label %pass, label %fail11
fail11:
  ret i64 11
pass:
  ret i64 0
}
