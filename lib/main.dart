import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

void main() {
  runApp(const MultiCookerBleTesterApp());
}

class MultiCookerBleTesterApp extends StatelessWidget {
  const MultiCookerBleTesterApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'MultiCooker BLE Tester',
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: Colors.blue,
      ),
      home: const BleTesterScreen(),
    );
  }
}

class BleTesterScreen extends StatefulWidget {
  const BleTesterScreen({super.key});

  @override
  State<BleTesterScreen> createState() => _BleTesterScreenState();
}

class _BleTesterScreenState extends State<BleTesterScreen> {
  static const String serviceUuid = '0000fff0-0000-1000-8000-00805f9b34fb';
  static const String writeUuid = '0000fff1-0000-1000-8000-00805f9b34fb';
  static const String notifyUuid = '0000fff2-0000-1000-8000-00805f9b34fb';

  final Map<String, ScanResult> _scanResultMap = {};
  final List<String> _logs = [];
  final List<int> _rxBuffer = [];

  StreamSubscription<List<ScanResult>>? _scanSubscription;
  StreamSubscription<List<int>>? _notifySubscription;
  StreamSubscription<BluetoothConnectionState>? _connectionSubscription;

  BluetoothDevice? _connectedDevice;
  BluetoothCharacteristic? _writeCharacteristic;
  BluetoothCharacteristic? _notifyCharacteristic;

  bool _isScanning = false;
  bool _isConnecting = false;
  bool _isConnected = false;
  bool _isWriting = false;
  String _statusText = '대기 중';
  CookerStatus? _lastCookerStatus;

  // Test control values.
  int _temperature1 = 120;
  int _minute1 = 5;
  int _temperature2 = 150;
  int _minute2 = 10;
  int _rgb = 1;
  int _onMusic = 1;
  int _offMusic = 1;

  List<ScanResult> get _scanResults {
    final results = _scanResultMap.values.toList();
    results.sort((a, b) {
      final likelyA = _isLikelyCooker(a) ? 1 : 0;
      final likelyB = _isLikelyCooker(b) ? 1 : 0;
      final byLikely = likelyB.compareTo(likelyA);
      if (byLikely != 0) return byLikely;
      return b.rssi.compareTo(a.rssi);
    });
    return results;
  }

  @override
  void dispose() {
    _scanSubscription?.cancel();
    _notifySubscription?.cancel();
    _connectionSubscription?.cancel();
    _connectedDevice?.disconnect();
    super.dispose();
  }

  Future<void> _requestPermissions() async {
    _log('권한 요청 시작');

    await [
      Permission.bluetoothScan,
      Permission.bluetoothConnect,
      Permission.locationWhenInUse,
    ].request();

    _log('권한 요청 완료');
  }

  Future<void> _startScan() async {
    if (_isScanning) return;

    setState(() {
      _isScanning = true;
      _statusText = 'BLE 스캔 중';
      _scanResultMap.clear();
    });

    try {
      await _requestPermissions();

      final adapterState = await FlutterBluePlus.adapterState.first;
      _log('Bluetooth adapter 상태: $adapterState');

      if (adapterState != BluetoothAdapterState.on) {
        _log('Bluetooth가 꺼져 있습니다. Android에서는 켜기 요청을 시도합니다.');
        try {
          await FlutterBluePlus.turnOn(timeout: 10);
        } catch (e) {
          _log('Bluetooth 켜기 요청 실패 또는 미지원: $e');
        }
      }

      await FlutterBluePlus.stopScan();
      await _scanSubscription?.cancel();

      _scanSubscription = FlutterBluePlus.scanResults.listen((results) {
        for (final result in results) {
          final key = result.device.remoteId.toString();
          _scanResultMap[key] = result;
        }
        if (mounted) setState(() {});
      });

      _log('스캔 시작');
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));
      await Future<void>.delayed(const Duration(seconds: 8));
      await FlutterBluePlus.stopScan();
      _log('스캔 종료: ${_scanResults.length}개 장치 발견');
    } catch (e) {
      _log('스캔 실패: $e');
      _showSnack('스캔 실패: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isScanning = false;
          _statusText = '스캔 완료';
        });
      }
    }
  }

  Future<void> _connect(ScanResult result) async {
    if (_isConnecting) return;

    setState(() {
      _isConnecting = true;
      _statusText = '연결 중';
      _writeCharacteristic = null;
      _notifyCharacteristic = null;
      _lastCookerStatus = null;
      _rxBuffer.clear();
    });

    final device = result.device;
    final name = _displayName(result);

    try {
      _log('연결 시도: $name / ${device.remoteId}');

      await _connectedDevice?.disconnect();
      await _notifySubscription?.cancel();
      await _connectionSubscription?.cancel();

      _connectionSubscription = device.connectionState.listen((state) {
        _log('연결 상태 변경: $state');
        if (mounted) {
          setState(() {
            _isConnected = state == BluetoothConnectionState.connected;
          });
        }
      });

      await device.connect(
        // flutter_blue_plus 2.x requires an explicit license type.
        // For personal/educational testing use License.nonprofit.
        // For company/commercial use, follow the package license terms.
        license: License.nonprofit,
        autoConnect: false,
        timeout: const Duration(seconds: 12),
      );

      try {
        final mtu = await device.requestMtu(185);
        _log('MTU 요청 결과: $mtu');
      } catch (e) {
        _log('MTU 요청 실패 또는 미지원: $e');
      }

      final services = await device.discoverServices();
      _log('Service 검색 완료: ${services.length}개');

      BluetoothCharacteristic? writeChar;
      BluetoothCharacteristic? notifyChar;

      for (final service in services) {
        _log('Service: ${service.uuid}');

        final isTargetService = _sameUuid(service.uuid, serviceUuid);
        for (final characteristic in service.characteristics) {
          _log(
            '  Characteristic: ${characteristic.uuid} '
            'read=${characteristic.properties.read} '
            'write=${characteristic.properties.write} '
            'writeNoResp=${characteristic.properties.writeWithoutResponse} '
            'notify=${characteristic.properties.notify}',
          );

          if (isTargetService && _sameUuid(characteristic.uuid, writeUuid)) {
            writeChar = characteristic;
          }
          if (isTargetService && _sameUuid(characteristic.uuid, notifyUuid)) {
            notifyChar = characteristic;
          }
        }
      }

      if (writeChar == null || notifyChar == null) {
        throw Exception('FFF0/FFF1/FFF2 BLE 특성을 찾지 못했습니다.');
      }

      _writeCharacteristic = writeChar;
      _notifyCharacteristic = notifyChar;
      _connectedDevice = device;

      await notifyChar.setNotifyValue(true);
      _log('Notify 구독 완료: ${notifyChar.uuid}');

      _notifySubscription = notifyChar.onValueReceived.listen((data) {
        _onNotifyData(data);
      });

      setState(() {
        _isConnected = true;
        _statusText = '연결됨: $name';
      });

      _showSnack('쿠커 연결 성공');
    } catch (e) {
      _log('연결 실패: $e');
      _showSnack('연결 실패: $e');
      try {
        await device.disconnect();
      } catch (_) {}
    } finally {
      if (mounted) {
        setState(() {
          _isConnecting = false;
        });
      }
    }
  }

  void _onNotifyData(List<int> data) {
    _log('RX raw: ${_hex(data)}');

    _rxBuffer.addAll(data);

    while (_rxBuffer.isNotEmpty) {
      final stxIndex = _rxBuffer.indexOf(MultiCookerProtocol.stx);
      if (stxIndex < 0) {
        _rxBuffer.clear();
        return;
      }

      if (stxIndex > 0) {
        _rxBuffer.removeRange(0, stxIndex);
      }

      if (_rxBuffer.length < 11) {
        return;
      }

      final possiblePacket = _rxBuffer.take(11).toList();
      if (possiblePacket.last != MultiCookerProtocol.etx) {
        _log('응답 패킷 ETX 위치가 맞지 않습니다. 버퍼를 한 칸 이동합니다.');
        _rxBuffer.removeAt(0);
        continue;
      }

      _rxBuffer.removeRange(0, 11);

      try {
        final status = MultiCookerProtocol.parseCookerPacket(possiblePacket);
        _log('RX parsed: $status');
        if (mounted) {
          setState(() {
            _lastCookerStatus = status;
            _statusText = '응답 수신 완료';
          });
        }
      } catch (e) {
        _log('응답 파싱 실패: $e / packet=${_hex(possiblePacket)}');
      }
    }
  }

  Future<void> _sendCookingPacket(int cookingState, String label) async {
    final steps = [
      CookStep(temperature: _temperature1, minute: _minute1),
      CookStep(temperature: _temperature2, minute: _minute2),
    ]..sort((a, b) => a.minute.compareTo(b.minute));

    final packet = MultiCookerProtocol.buildCookingPacket(
      steps: steps,
      cookingState: cookingState,
      onMusic: _onMusic,
      offMusic: _offMusic,
      rgb: _rgb,
    );

    await _writePacket(label, packet);
  }

  Future<void> _sendReadyPacket() => _sendCookingPacket(
        MultiCookerProtocol.cookingReady,
        '조리 대기 패킷',
      );

  Future<void> _sendStartPacket() => _sendCookingPacket(
        MultiCookerProtocol.cookingStart,
        '조리 시작 패킷',
      );

  Future<void> _sendStopPacket() => _sendCookingPacket(
        MultiCookerProtocol.cookingStop,
        '조리 중단 패킷',
      );

  Future<void> _sendLedPreview() async {
    final packet = MultiCookerProtocol.buildLedPacket(
      rgb: _rgb,
      preview: true,
      apply: false,
    );
    await _writePacket('LED 미리보기 패킷', packet);
  }

  Future<void> _sendLedApply() async {
    final packet = MultiCookerProtocol.buildLedPacket(
      rgb: _rgb,
      preview: false,
      apply: true,
    );
    await _writePacket('LED 적용 패킷', packet);
  }

  Future<void> _sendSoundPreview() async {
    final packet = MultiCookerProtocol.buildSoundPacket(
      onMusic: _onMusic,
      offMusic: _offMusic,
      preview: true,
      apply: false,
    );
    await _writePacket('효과음 미리듣기 패킷', packet);
  }

  Future<void> _sendSoundApply() async {
    final packet = MultiCookerProtocol.buildSoundPacket(
      onMusic: _onMusic,
      offMusic: _offMusic,
      preview: false,
      apply: true,
    );
    await _writePacket('효과음 적용 패킷', packet);
  }

  Future<void> _writePacket(String label, List<int> packet) async {
    final writeChar = _writeCharacteristic;
    if (writeChar == null) {
      _showSnack('아직 연결되지 않았습니다.');
      return;
    }

    if (_isWriting) {
      _showSnack('이전 전송이 아직 끝나지 않았습니다.');
      return;
    }

    setState(() => _isWriting = true);

    try {
      _rxBuffer.clear();
      _log('TX $label 전체(${packet.length}B): ${_hex(packet)}');

      // FB300BC_S Serial Write Characteristic often rejects one 32-byte write
      // even when Android reports a large MTU. Send the cooker frame as a BLE
      // serial stream split into <=20 byte chunks.
      await _writeInChunks(writeChar, packet, chunkSize: 20);

      _log('TX 완료: 20바이트 이하 단위로 분할 전송 완료');
      _showSnack('전송 완료');
    } catch (e) {
      _log('TX 실패: $e');
      _showSnack('전송 실패: $e');
    } finally {
      if (mounted) setState(() => _isWriting = false);
    }
  }

  Future<void> _writeInChunks(
    BluetoothCharacteristic writeChar,
    List<int> packet, {
    required int chunkSize,
  }) async {
    final chunks = <List<int>>[];
    for (int offset = 0; offset < packet.length; offset += chunkSize) {
      final end = math.min(offset + chunkSize, packet.length);
      chunks.add(packet.sublist(offset, end));
    }

    for (int i = 0; i < chunks.length; i++) {
      final chunk = chunks[i];
      _log('TX chunk ${i + 1}/${chunks.length} (${chunk.length}B): ${_hex(chunk)}');
      await writeChar.write(chunk, withoutResponse: false);
      await Future<void>.delayed(const Duration(milliseconds: 15));
    }
  }

  Future<void> _disconnect() async {
    try {
      await _notifySubscription?.cancel();
      await _connectionSubscription?.cancel();
      await _connectedDevice?.disconnect();
      _log('연결 해제 완료');
    } catch (e) {
      _log('연결 해제 실패: $e');
    } finally {
      if (mounted) {
        setState(() {
          _connectedDevice = null;
          _writeCharacteristic = null;
          _notifyCharacteristic = null;
          _isConnected = false;
          _statusText = '연결 해제됨';
        });
      }
    }
  }

  bool _isLikelyCooker(ScanResult result) {
    final name = _displayName(result).toLowerCase();
    final serviceList = result.advertisementData.serviceUuids
        .map((uuid) => uuid.toString().toLowerCase())
        .toList();

    return name.contains('fb300') ||
        name.contains('cooker') ||
        serviceList.any((uuid) => uuid.contains('fff0'));
  }

  String _displayName(ScanResult result) {
    final platformName = result.device.platformName;
    final advName = result.advertisementData.advName;

    if (platformName.trim().isNotEmpty) return platformName;
    if (advName.trim().isNotEmpty) return advName;
    return '이름 없음';
  }

  bool _sameUuid(Guid actual, String expected) {
    final actualText = actual.toString().toLowerCase();
    final expectedText = expected.toLowerCase();
    final shortExpected = expectedText.substring(4, 8);

    return actualText == expectedText || actualText == shortExpected;
  }

  void _log(String message) {
    final time = DateTime.now();
    final hh = time.hour.toString().padLeft(2, '0');
    final mm = time.minute.toString().padLeft(2, '0');
    final ss = time.second.toString().padLeft(2, '0');

    if (!mounted) {
      _logs.insert(0, '[$hh:$mm:$ss] $message');
      return;
    }

    setState(() {
      _logs.insert(0, '[$hh:$mm:$ss] $message');
      if (_logs.length > 180) {
        _logs.removeRange(180, _logs.length);
      }
    });
  }

  String _hex(List<int> bytes) {
    return bytes
        .map((value) => value.toRadixString(16).padLeft(2, '0').toUpperCase())
        .join(' ');
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('멀티쿠커 BLE 테스트'),
        actions: [
          IconButton(
            onPressed: () {
              setState(() => _logs.clear());
            },
            icon: const Icon(Icons.delete_outline),
            tooltip: '로그 지우기',
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _StatusCard(
              statusText: _statusText,
              isConnected: _isConnected,
              lastCookerStatus: _lastCookerStatus,
            ),
            const SizedBox(height: 12),
            _buildConnectionButtons(),
            const SizedBox(height: 16),
            _buildCookingControlCard(),
            const SizedBox(height: 12),
            _buildLedSoundCard(),
            const SizedBox(height: 20),
            Text(
              '검색된 BLE 장치',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            if (_scanResults.isEmpty)
              const Text('아직 검색된 장치가 없습니다. 스캔을 눌러 주십시오.'),
            for (final result in _scanResults)
              Card(
                child: ListTile(
                  leading: Icon(
                    _isLikelyCooker(result)
                        ? Icons.local_fire_department
                        : Icons.bluetooth,
                  ),
                  title: Text(_displayName(result)),
                  subtitle: Text(
                    'ID: ${result.device.remoteId}\nRSSI: ${result.rssi}\nServices: ${result.advertisementData.serviceUuids.join(', ')}',
                  ),
                  isThreeLine: true,
                  trailing: _isConnecting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.chevron_right),
                  onTap: _isConnecting ? null : () => _connect(result),
                ),
              ),
            const SizedBox(height: 20),
            Text(
              '통신 로그',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Theme.of(context).dividerColor),
              ),
              child: _logs.isEmpty
                  ? const Text('로그가 없습니다.')
                  : SelectableText(
                      _logs.join('\n'),
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildConnectionButtons() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilledButton.icon(
          onPressed: _isScanning ? null : _startScan,
          icon: _isScanning
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.search),
          label: Text(_isScanning ? '스캔 중' : '스캔'),
        ),
        OutlinedButton.icon(
          onPressed: _isConnected ? _disconnect : null,
          icon: const Icon(Icons.link_off),
          label: const Text('연결 해제'),
        ),
      ],
    );
  }

  Widget _buildCookingControlCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('조리 온도/시간 테스트', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            _NumberControlRow(
              label: 'Step 1 온도',
              value: _temperature1,
              min: 40,
              max: 200,
              suffix: '℃',
              onChanged: (value) => setState(() => _temperature1 = value),
            ),
            _NumberControlRow(
              label: 'Step 1 시간',
              value: _minute1,
              min: 1,
              max: 90,
              suffix: '분',
              onChanged: (value) => setState(() => _minute1 = value),
            ),
            _NumberControlRow(
              label: 'Step 2 온도',
              value: _temperature2,
              min: 40,
              max: 200,
              suffix: '℃',
              onChanged: (value) => setState(() => _temperature2 = value),
            ),
            _NumberControlRow(
              label: 'Step 2 시간',
              value: _minute2,
              min: 1,
              max: 90,
              suffix: '분',
              onChanged: (value) => setState(() => _minute2 = value),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _isConnected && !_isWriting ? _sendReadyPacket : null,
                  icon: const Icon(Icons.settings_remote_outlined),
                  label: const Text('대기 패킷'),
                ),
                FilledButton.icon(
                  onPressed: _isConnected && !_isWriting ? _sendStartPacket : null,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('시작 패킷'),
                ),
                OutlinedButton.icon(
                  onPressed: _isConnected && !_isWriting ? _sendStopPacket : null,
                  icon: const Icon(Icons.stop),
                  label: const Text('중단 패킷'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text('전송은 32바이트 프레임을 20바이트 이하 BLE write로 나누어 보냅니다.'),
          ],
        ),
      ),
    );
  }

  Widget _buildLedSoundCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('LED / 효과음 테스트', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            _NumberControlRow(
              label: 'RGB 번호',
              value: _rgb,
              min: 0,
              max: 255,
              suffix: '',
              onChanged: (value) => setState(() => _rgb = value),
            ),
            _NumberControlRow(
              label: 'ON Music',
              value: _onMusic,
              min: 0,
              max: 255,
              suffix: '',
              onChanged: (value) => setState(() => _onMusic = value),
            ),
            _NumberControlRow(
              label: 'OFF Music',
              value: _offMusic,
              min: 0,
              max: 255,
              suffix: '',
              onChanged: (value) => setState(() => _offMusic = value),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _isConnected && !_isWriting ? _sendLedPreview : null,
                  icon: const Icon(Icons.lightbulb_outline),
                  label: const Text('LED 미리보기'),
                ),
                FilledButton.icon(
                  onPressed: _isConnected && !_isWriting ? _sendLedApply : null,
                  icon: const Icon(Icons.check),
                  label: const Text('LED 적용'),
                ),
                OutlinedButton.icon(
                  onPressed: _isConnected && !_isWriting ? _sendSoundPreview : null,
                  icon: const Icon(Icons.volume_up_outlined),
                  label: const Text('효과음 미리듣기'),
                ),
                FilledButton.icon(
                  onPressed: _isConnected && !_isWriting ? _sendSoundApply : null,
                  icon: const Icon(Icons.music_note),
                  label: const Text('효과음 적용'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _NumberControlRow extends StatelessWidget {
  final String label;
  final int value;
  final int min;
  final int max;
  final String suffix;
  final ValueChanged<int> onChanged;

  const _NumberControlRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.suffix,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(width: 92, child: Text(label)),
          IconButton(
            onPressed: value <= min ? null : () => onChanged((value - 1).clamp(min, max)),
            icon: const Icon(Icons.remove_circle_outline),
          ),
          SizedBox(
            width: 72,
            child: Text(
              '$value$suffix',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          IconButton(
            onPressed: value >= max ? null : () => onChanged((value + 1).clamp(min, max)),
            icon: const Icon(Icons.add_circle_outline),
          ),
          Expanded(
            child: Slider(
              value: value.toDouble(),
              min: min.toDouble(),
              max: max.toDouble(),
              divisions: max - min,
              label: '$value$suffix',
              onChanged: (newValue) => onChanged(newValue.round().clamp(min, max)),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  final String statusText;
  final bool isConnected;
  final CookerStatus? lastCookerStatus;

  const _StatusCard({
    required this.statusText,
    required this.isConnected,
    required this.lastCookerStatus,
  });

  @override
  Widget build(BuildContext context) {
    final status = lastCookerStatus;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(isConnected ? Icons.bluetooth_connected : Icons.bluetooth),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    statusText,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (status == null)
              const Text('아직 쿠커 응답이 없습니다.')
            else ...[
              Text('조리 상태: ${status.cookingState}'),
              Text('구간 정보: ${status.section}'),
              Text('현재 온도: ${status.currentTemperature}℃'),
              Text('현재 시간: ${status.currentMinute}분 ${status.currentSecond}초'),
              Text('RGB: ${status.rgb}'),
              Text('ON Music: ${status.onMusic}'),
              Text('OFF Music: ${status.offMusic}'),
            ],
          ],
        ),
      ),
    );
  }
}

class MultiCookerProtocol {
  static const int stx = 0x5E;
  static const int etx = 0x5F;

  static const int modeCooking = 0x00;
  static const int modeSound = 0x01;
  static const int modeLed = 0x02;

  static const int cookingReady = 0x00;
  static const int cookingStart = 0x01;
  static const int cookingStop = 0x02;

  static List<int> buildCookingPacket({
    required List<CookStep> steps,
    required int cookingState,
    int onMusic = 0x01,
    int offMusic = 0x01,
    int soundPreview = 0x00,
    int soundApply = 0x00,
    int rgb = 0x01,
    int ledPreview = 0x00,
    int ledApply = 0x00,
  }) {
    return _buildPacket(
      mode: modeCooking,
      steps: steps,
      cookingState: cookingState,
      onMusic: onMusic,
      offMusic: offMusic,
      soundPreview: soundPreview,
      soundApply: soundApply,
      rgb: rgb,
      ledPreview: ledPreview,
      ledApply: ledApply,
    );
  }

  static List<int> buildLedPacket({
    required int rgb,
    required bool preview,
    required bool apply,
  }) {
    return _buildPacket(
      mode: modeLed,
      steps: const [],
      cookingState: cookingReady,
      rgb: rgb,
      ledPreview: preview ? 1 : 0,
      ledApply: apply ? 1 : 0,
    );
  }

  static List<int> buildSoundPacket({
    required int onMusic,
    required int offMusic,
    required bool preview,
    required bool apply,
  }) {
    return _buildPacket(
      mode: modeSound,
      steps: const [],
      cookingState: cookingReady,
      onMusic: onMusic,
      offMusic: offMusic,
      soundPreview: preview ? 1 : 0,
      soundApply: apply ? 1 : 0,
    );
  }

  static List<int> _buildPacket({
    required int mode,
    required List<CookStep> steps,
    required int cookingState,
    int onMusic = 0x01,
    int offMusic = 0x01,
    int soundPreview = 0x00,
    int soundApply = 0x00,
    int rgb = 0x01,
    int ledPreview = 0x00,
    int ledApply = 0x00,
  }) {
    final packet = List<int>.filled(32, 0x00);
    packet[0] = stx;
    packet[1] = mode.clamp(0, 255);

    final sortedSteps = [...steps]
      ..sort((a, b) => a.minute.compareTo(b.minute));

    for (int i = 0; i < 10; i++) {
      final temperatureIndex = 2 + (i * 2);
      final minuteIndex = 3 + (i * 2);

      if (i < sortedSteps.length) {
        packet[temperatureIndex] = sortedSteps[i].temperature.clamp(0, 255);
        packet[minuteIndex] = sortedSteps[i].minute.clamp(0, 255);
      }
    }

    packet[22] = cookingState.clamp(0, 255);
    packet[23] = onMusic.clamp(0, 255);
    packet[24] = offMusic.clamp(0, 255);
    packet[25] = soundPreview.clamp(0, 255);
    packet[26] = soundApply.clamp(0, 255);
    packet[27] = rgb.clamp(0, 255);
    packet[28] = ledPreview.clamp(0, 255);
    packet[29] = ledApply.clamp(0, 255);

    packet[30] = checksum(packet, start: 1, endInclusive: 29);
    packet[31] = etx;

    return packet;
  }

  static CookerStatus parseCookerPacket(List<int> data) {
    if (data.length != 11) {
      throw FormatException('응답은 11바이트여야 합니다. length=${data.length}');
    }
    if (data[0] != stx || data[10] != etx) {
      throw const FormatException('STX 또는 ETX가 일치하지 않습니다.');
    }

    final expectedChecksum = checksum(data, start: 1, endInclusive: 8);
    final receivedChecksum = data[9];
    if (expectedChecksum != receivedChecksum) {
      throw FormatException(
        '체크섬 불일치 expected=$expectedChecksum, received=$receivedChecksum',
      );
    }

    return CookerStatus(
      cookingState: data[1],
      section: data[2],
      currentTemperature: data[3],
      currentMinute: data[4],
      currentSecond: data[5],
      rgb: data[6],
      onMusic: data[7],
      offMusic: data[8],
    );
  }

  static int checksum(
    List<int> data, {
    required int start,
    required int endInclusive,
  }) {
    int sum = 0;
    for (int i = start; i <= endInclusive; i++) {
      sum += data[i];
    }
    return sum & 0xFF;
  }
}

class CookStep {
  final int temperature;
  final int minute;

  const CookStep({
    required this.temperature,
    required this.minute,
  });
}

class CookerStatus {
  final int cookingState;
  final int section;
  final int currentTemperature;
  final int currentMinute;
  final int currentSecond;
  final int rgb;
  final int onMusic;
  final int offMusic;

  const CookerStatus({
    required this.cookingState,
    required this.section,
    required this.currentTemperature,
    required this.currentMinute,
    required this.currentSecond,
    required this.rgb,
    required this.onMusic,
    required this.offMusic,
  });

  @override
  String toString() {
    return 'CookerStatus('
        'state=$cookingState, '
        'section=$section, '
        'temp=$currentTemperature, '
        'time=$currentMinute:$currentSecond, '
        'rgb=$rgb, '
        'onMusic=$onMusic, '
        'offMusic=$offMusic'
        ')';
  }
}
