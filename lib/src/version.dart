/// 版本号单一来源：打包时由 CI 从 pubspec.yaml 读取并注入
/// `flutter build apk --dart-define=APP_VERSION=1.10.0`
/// 本地直接 flutter run 时回退到下面的默认值。
const appVersionDefault = '1.10.0';

const appVersion = String.fromEnvironment('APP_VERSION',
    defaultValue: appVersionDefault);
