# 이 폴더에 대하여
flutter_rhwp(JAICHANGPARK/flutter_rhwp, MIT) 커밋 0a69a4b4e661fa3e49337137963b6350898c602d 의 사본이다.
아래 한 가지만 고쳤다. 나머지는 원본 그대로다.

- rust/vendor/rhwp/src/renderer/layout.rs `compute_tac_leading_width`:
  한 문단에 글자처럼 취급되는 표가 둘 이상이어서 둘째 표가 둘째 줄에 놓이는 문서에서,
  둘째 표가 첫 줄의 공백 폭만큼 오른쪽으로 밀려 쪽 밖으로 잘리던 문제를 고쳤다.
  (확인 문서: 2026년_운영위원회송년회.hwp 9쪽 — 한컴 PDF와 같은 위치로 나옴, 나머지 11쪽은 결과 동일)
