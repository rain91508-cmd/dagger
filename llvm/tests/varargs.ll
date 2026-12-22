target triple = "dagger64-unknown-elf"
; Varargs: va_list is a plain pointer over the contiguous slot area;
; named slots in mailbox, rest spill to stack slots.
declare void @llvm.va_start(ptr)
declare void @llvm.va_end(ptr)
define i64 @vsum(i64 %n, ...) {
entry:
  %ap = alloca ptr
  call void @llvm.va_start(ptr %ap)
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %loop]
  %acc = phi i64 [0, %entry], [%accnext, %loop]
  %v = va_arg ptr %ap, i64
  %accnext = add i64 %acc, %v
  %inext = add i64 %i, 1
  %done = icmp eq i64 %inext, %n
  br i1 %done, label %out, label %loop
out:
  call void @llvm.va_end(ptr %ap)
  ret i64 %accnext
}
define i64 @main() {
entry:
  ; 1 named + 10 varargs: crosses mailbox into stack slots.
  %s = call i64 (i64, ...) @vsum(i64 10, i64 1, i64 2, i64 3, i64 4,
                                 i64 5, i64 6, i64 7, i64 8, i64 9, i64 10)
  %sok = icmp eq i64 %s, 55
  br i1 %sok, label %c2, label %fail1
fail1:
  ret i64 1
c2:
  %t = call i64 (i64, ...) @vsum(i64 3, i64 10, i64 20, i64 12)
  %tok = icmp eq i64 %t, 42
  br i1 %tok, label %pass, label %fail2
fail2:
  ret i64 2
pass:
  ret i64 0
}
