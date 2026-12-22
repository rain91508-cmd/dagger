target triple = "dagger64-unknown-elf"
; FP arithmetic selects to FP48 forms and executes; i128 div/rem still
; legalizes to the __divti3 libcall (compile-only symbol check in the
; runner; the runtime implementation is llvm/runtime/divti3.c).
; i128 add/mul narrow to s64 pairs and execute via main.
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
  %s = call double @fadd(double 1.5, double 2.25)
  %sok = fcmp oeq double %s, 3.75
  br i1 %sok, label %c2, label %fail1
fail1:
  ret i64 1
c2:
  %p = call float @fmul(float 1.5, float 4.0)
  %pok = fcmp oeq float %p, 6.0
  br i1 %pok, label %c3, label %fail2
fail2:
  ret i64 2
c3:
  %a = add i128 18446744073709551615, 1
  %b = trunc i128 %a to i64
  %bok = icmp eq i64 %b, 0
  br i1 %bok, label %c4, label %fail3
fail3:
  ret i64 3
c4:
  %m = mul i128 4294967296, 4294967296
  %hi = lshr i128 %m, 64
  %hit = trunc i128 %hi to i64
  %hok = icmp eq i64 %hit, 1
  br i1 %hok, label %pass, label %fail4
fail4:
  ret i64 4
pass:
  ret i64 0
}
