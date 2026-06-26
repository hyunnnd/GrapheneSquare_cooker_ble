# MultiCooker BLE Tester v1.0.2

멀티쿠커 BLE 통신 검수용 Flutter 앱입니다.

## 주요 기능

- BLE 스캔
- FB300 / Cooker / FFF0 Service 장치 우선 표시
- FFF0 Service 연결
- FFF1 Write Characteristic 전송
- FFF2 Notify Characteristic 수신
- 32바이트 멀티쿠커 패킷 생성
- 32바이트 패킷을 20바이트 이하 chunk로 분할 write
- 조리 온도/시간 테스트
- LED RGB 번호 테스트
- 효과음 ON/OFF 번호 테스트
- RX 11바이트 응답 파싱

## 실행

```bash
flutter clean
flutter pub get
flutter run
```

실제 BLE 쿠커 검수는 에뮬레이터가 아니라 Android 휴대폰에서 실행해야 합니다.

```bash
flutter devices
flutter run -d <휴대폰_DEVICE_ID>
```

## GATT_INVALID_ATTRIBUTE_LENGTH 해결

FB300BC_S 계열의 Serial Write Characteristic은 Android에서 MTU가 크게 잡혀도 32바이트 write를 한 번에 받지 못할 수 있습니다.
이 앱은 32바이트 패킷을 20바이트 + 12바이트로 나누어 전송합니다.

로그 예시:

```text
TX 조리 시작 패킷 전체(32B): ...
TX chunk 1/2 (20B): ...
TX chunk 2/2 (12B): ...
TX 완료: 20바이트 이하 단위로 분할 전송 완료
```

## 응답이 안 올 때 확인

전송 성공과 응답 수신은 다른 문제입니다.
전송 성공 후에도 RX가 없으면 아래를 확인해야 합니다.

1. 쿠커 펌웨어가 20B + 12B로 들어온 UART stream을 32바이트 프레임으로 합치는지
2. 앱에서 보내는 패킷 구조가 엑셀 프로토콜과 정확히 일치하는지
3. 체크섬 범위가 펌웨어 구현과 일치하는지
4. 쿠커가 명령 수신 후 반드시 11바이트 응답을 보내도록 구현되어 있는지
5. Notify 0xFFF2가 활성화되었는지

현재 앱은 Notify 0xFFF2 setNotifyValue(true)를 수행합니다.
