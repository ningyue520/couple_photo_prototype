/// 真机内测体验版编译期门控开关：
/// - 正式版默认 `false`（Tree-shaking 后零 UI、零入口、零痕迹）；
/// - 仅在构建真机测试体验包时传 `--dart-define=WITHYOU_TEST_LAB=true` 开启。
const bool kWithYouTestLabEnabled = bool.fromEnvironment(
  'WITHYOU_TEST_LAB',
  defaultValue: false,
);
