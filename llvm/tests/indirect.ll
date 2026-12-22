target triple = "dagger64-unknown-elf"
; Indirect calls through function pointers; switch lowering.
define i64 @inc(i64 %x) {
entry:
  %r = add i64 %x, 1
  ret i64 %r
}
define i64 @dbl(i64 %x) {
entry:
  %r = add i64 %x, %x
  ret i64 %r
}
define i64 @apply(ptr %f, i64 %x) {
entry:
  %r = call i64 %f(i64 %x)
  ret i64 %r
}
define i64 @classify(i64 %x) {
entry:
  switch i64 %x, label %other [
    i64 0, label %zero
    i64 1, label %one
    i64 2, label %two
    i64 3, label %three
    i64 4, label %four
    i64 5, label %five
    i64 6, label %six
    i64 7, label %seven
  ]
zero:
  ret i64 100
one:
  ret i64 101
two:
  ret i64 102
three:
  ret i64 103
four:
  ret i64 104
five:
  ret i64 105
six:
  ret i64 106
seven:
  ret i64 107
other:
  ret i64 999
}
define i64 @main() {
entry:
  %a = call i64 @apply(ptr @inc, i64 41)
  %aok = icmp eq i64 %a, 42
  br i1 %aok, label %c2, label %fail1
fail1:
  ret i64 1
c2:
  %b = call i64 @apply(ptr @dbl, i64 21)
  %bok = icmp eq i64 %b, 42
  br i1 %bok, label %c3, label %fail2
fail2:
  ret i64 2
c3:
  %s = call i64 @classify(i64 5)
  %sok = icmp eq i64 %s, 105
  br i1 %sok, label %c4, label %fail3
fail3:
  ret i64 3
c4:
  %t = call i64 @classify(i64 42)
  %tok = icmp eq i64 %t, 999
  br i1 %tok, label %pass, label %fail4
fail4:
  ret i64 4
pass:
  ret i64 0
}
