import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../proto/frame.dart';

/// 链路状态
enum LinkState {
  /// 未连接
  idle,

  /// 正在连接
  connecting,

  /// 已连接，数据正常
  connected,

  /// 连接曾经建立但已断开
  lost,

  /// 连接失败（尚未成功过）
  failed,
}

/// 与 ESP32-C3 的 TCP 长连接
///
/// 设计要点（针对 C3 内存小、只支持 2.4G 的特性）：
/// 1. 只维持一条 TCP 连接，不做并发；
/// 2. 按行读取 JSON，单行解析失败直接丢弃，不影响后续数据；
/// 3. 3 秒收不到任何报文即判定断线，自动重连（退避 1-3 秒）；
/// 4. 发送失败不抛异常，交由看门狗统一处理重连。
class TcpClient {
  TcpClient({this.host = '192.168.4.1', this.port = 8080});

  String host;
  int port;

  Socket? _socket;
  StreamSubscription<String>? _lineSub;
  Timer? _watchdog;
  Timer? _retryTimer;
  DateTime _lastRx = DateTime.fromMillisecondsSinceEpoch(0);
  bool _closing = false;
  bool _handlingLoss = false;
  int _attempt = 0;

  final StreamController<LinkState> _stateCtrl =
      StreamController<LinkState>.broadcast();
  final StreamController<DeviceFrame> _frameCtrl =
      StreamController<DeviceFrame>.broadcast();

  Stream<LinkState> get stateStream => _stateCtrl.stream;
  Stream<DeviceFrame> get frameStream => _frameCtrl.stream;

  LinkState _state = LinkState.idle;
  LinkState get state => _state;

  /// 发起连接。返回是否成功（失败会自动排队重连）。
  Future<bool> connect() async {
    _closing = false;
    _retryTimer?.cancel();
    await _teardown();

    _emit(LinkState.connecting);
    try {
      final socket = await Socket.connect(
        host,
        port,
        timeout: const Duration(seconds: 5),
      );
      socket.setOption(SocketOption.tcpNoDelay, true);
      _socket = socket;
      _lastRx = DateTime.now();
      _attempt = 0;
      _handlingLoss = false;

      _lineSub = socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            _onLine,
            onError: (_) => _handleLost(),
            onDone: _handleLost,
            cancelOnError: true,
          );

      _startWatchdog();
      _emit(LinkState.connected);
      return true;
    } catch (_) {
      _emit(LinkState.failed);
      _scheduleRetry();
      return false;
    }
  }

  void _onLine(String line) {
    _lastRx = DateTime.now();
    final frame = DeviceFrame.tryParse(line);
    if (frame != null && !_frameCtrl.isClosed) {
      _frameCtrl.add(frame);
    }
  }

  /// 发送一条命令（自动补 \n）
  void send(String line) {
    final socket = _socket;
    if (socket == null) return;
    try {
      socket.write('$line\n');
    } catch (_) {
      _handleLost();
    }
  }

  void _startWatchdog() {
    _watchdog?.cancel();
    _watchdog = Timer.periodic(const Duration(seconds: 1), (_) {
      if (DateTime.now().difference(_lastRx).inSeconds >= 3) {
        _handleLost();
      }
    });
  }

  /// 断线统一处理：只处理一次，随后排队重连
  void _handleLost() {
    if (_handlingLoss || _closing) return;
    _handlingLoss = true;
    _watchdog?.cancel();
    _lineSub?.cancel();
    _lineSub = null;
    _socket?.destroy();
    _socket = null;
    _emit(LinkState.lost);
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_closing) return;
    _retryTimer?.cancel();
    _attempt = (_attempt + 1).clamp(1, 3);
    _retryTimer = Timer(Duration(seconds: _attempt), () {
      if (!_closing) connect();
    });
  }

  void _emit(LinkState s) {
    _state = s;
    if (!_stateCtrl.isClosed) _stateCtrl.add(s);
  }

  Future<void> _teardown() async {
    _watchdog?.cancel();
    _watchdog = null;
    await _lineSub?.cancel();
    _lineSub = null;
    _socket?.destroy();
    _socket = null;
  }

  /// 主动断开（用户退出连接时调用，不再自动重连）
  Future<void> disconnect() async {
    _closing = true;
    _retryTimer?.cancel();
    await _teardown();
    _emit(LinkState.idle);
  }

  Future<void> dispose() async {
    _closing = true;
    _retryTimer?.cancel();
    await _teardown();
    await _stateCtrl.close();
    await _frameCtrl.close();
  }
}
