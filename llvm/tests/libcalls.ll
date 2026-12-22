target triple = "dagger64-unknown-elf"
; Compile-only: FP arithmetic and i128 div/rem lower to libcalls this
; chunk; i128 add/mul narrow to s64 pairs and execute via main.
define double @fadd(double %a, double %b) {
entry:
  %s = fadd double %a, %b
  ret double %s
}
define float @fmul(float %a, float %b) {
entry:
  %p = fmul float %a, %b
  ret float %p
}
define i128 @div128(i128 %a, i128 %b) {
entry:
  %q = sdiv i128 %a, %b
  ret i128 %q
}
define i64 @main() {
entry:
  %a = add i128 18446744073709551615, 1
  %b = trunc i128 %a to i64
  %bok = icmp eq i64 %b, 0
  br i1 %bok, label %c2, label %fail1
fail1:
  ret i64 1
c2:
  %m = mul i128 4294967296, 4294967296
  %hi = lshr i128 %m, 64
  %hit = trunc i128 %hi to i64
  %hok = icmp eq i64 %hit, 1
  br i1 %hok, label %pass, label %fail2
fail2:
  ret i64 2
pass:
  ret i64 0
}
