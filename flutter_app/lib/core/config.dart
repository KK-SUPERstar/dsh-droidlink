import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// 一台电脑的配对结果。凭据 = `deviceId.deviceSecret`，和网页端同一个形状。
class Account {
  final String baseUrl;
  final String deviceId;
  final String deviceSecret;
  final String? machine;
  final String? keyId;
  final String? keyFp;

  const Account({
    required this.baseUrl,
    required this.deviceId,
    required this.deviceSecret,
    this.machine,
    this.keyId,
    this.keyFp,
  });

  String get credential => '$deviceId.$deviceSecret';

  Account copyWith({String? baseUrl, String? machine}) => Account(
        baseUrl: baseUrl ?? this.baseUrl,
        deviceId: deviceId,
        deviceSecret: deviceSecret,
        machine: machine ?? this.machine,
        keyId: keyId,
        keyFp: keyFp,
      );

  Map<String, dynamic> toJson() => {
        'baseUrl': baseUrl,
        'deviceId': deviceId,
        'deviceSecret': deviceSecret,
        'machine': machine,
        'keyId': keyId,
        'keyFp': keyFp,
      };

  static Account? fromJson(Map<String, dynamic>? json) {
    if (json == null) return null;
    final baseUrl = json['baseUrl'] as String?;
    final id = json['deviceId'] as String?;
    final secret = json['deviceSecret'] as String?;
    if (baseUrl == null || id == null || secret == null) return null;
    return Account(
      baseUrl: baseUrl,
      deviceId: id,
      deviceSecret: secret,
      machine: json['machine'] as String?,
      keyId: json['keyId'] as String?,
      keyFp: json['keyFp'] as String?,
    );
  }
}

/// 保存/读取配对结果。**只存一份**：这台手机当前连的那台电脑。
///
/// 这里先用 SharedPreferences（明文落盘，受 Android app 沙箱保护）。
/// 换成 Keystore 包装的那一层是服务端方案文档里的 P1 项，接口保持不变。
class AccountStore {
  static const _key = 'dsh.account.v1';

  Future<Account?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return null;
    try {
      return Account.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  Future<void> save(Account account) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(account.toJson()));
  }

  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}
