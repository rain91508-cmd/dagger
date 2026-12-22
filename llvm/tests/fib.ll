target triple = "dagger64-unknown-elf"
; Recursion (LR save/restore), loops, PHI parallel copies (swap).
define i64 @fib(i64 %n) {
entry:
  %small = icmp ult i64 %n, 2
  br i1 %small, label %base, label %rec
base:
  ret i64 %n
rec:
  %n1 = sub i64 %n, 1
  %a = call i64 @fib(i64 %n1)
  %n2 = sub i64 %n, 2
  %b = call i64 @fib(i64 %n2)
  %s = add i64 %a, %b
  ret i64 %s
}
define i64 @main() {
entry:
  %f = call i64 @fib(i64 15)
  %fok = icmp eq i64 %f, 610
  br i1 %fok, label %loop_init, label %fail1
fail1:
  ret i64 1
loop_init:
  br label %loop
loop:
  %i = phi i64 [0, %loop_init], [%inext, %loop]
  %x = phi i64 [1, %loop_init], [%y, %loop]
  %y = phi i64 [2, %loop_init], [%x, %loop]
  %inext = add i64 %i, 1
  %done = icmp eq i64 %inext, 11
  br i1 %done, label %check, label %loop
check:
  ; 11 iterations, 10 back-edge swaps: last-iteration x back to 1, y back to 2
  %xok = icmp eq i64 %x, 1
  %yok = icmp eq i64 %y, 2
  %both = and i1 %xok, %yok
  br i1 %both, label %pass, label %fail2
fail2:
  ret i64 2
pass:
  ret i64 0
}
