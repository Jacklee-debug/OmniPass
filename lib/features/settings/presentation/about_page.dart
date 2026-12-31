import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/theme.dart';
import '../../../core/app_info.dart';
import '../../../core/feedback/catalog_feedback.dart';

/// 关于应用（信息 + 支持）：新手引导/常见问题/应用信息/隐私说明/用户反馈。
class AboutPage extends StatelessWidget {
  final bool embedded;
  const AboutPage({this.embedded = false, super.key});

  static const _version = kAppVersionWithBuild;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !embedded,
        title: const Text('关于应用'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // 新手引导
          _section('新手引导', Icons.rocket_launch_outlined, [
            const Text(
              'OmniPass = 防遗忘：该续的不忘续、该花的不忘花。',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            const Text(
              '三层模型：商户（谁）→ 权益类型（什么卡）→ 条目（具体内容）',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            const Text('1. 设置中心 → 商户管理 → 新增商户（建档：品种 + 条目模板）'),
            const Text('2. 添加权益：选商户 → 权益类型自动限定 → 名称自动=商户+权益类型'),
            const Text('3. 录条目：先选条目类型，再按提示填写对应字段'),
            const Text('4. 设有效期与续费：到期日 + 续费周期 + 自动续费'),
            const Text('5. 到期提醒自动跑：手动续费多档防停、自动续费前提醒确认'),
          ]),
          // 条目类型速查
          _section('条目类型速查', Icons.menu_book_outlined, [
            const Text(
              '每种类型的字段不同，请按实际业务选择：',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            const Text('余额：初始储值 / 当前余额（API 预付金额）'),
            const Text('次数：总次数 / 剩余次数'),
            const Text('时长：按小时填写总时长 / 剩余时长'),
            const Text('张数：按张填写总张数 / 剩余张数'),
            const Text('积分：当前积分（初始可空）'),
            const Text('里程：当前里程（初始可空）'),
            const Text('服务权益：无数量，看服务期限和续费'),
            const Text('信用额度：总授信 / 当前可用额度'),
            const Text('欠款：原始欠款 / 当前待还'),
            const Text('使用额度：初始额度 / 当前可用量（Credits/Token）'),
            const SizedBox(height: 6),
            const Text(
              '续费：周期（一次性/按月/按季/按年）+ 自动续费——'
              '自动=到期前 3 天提醒确认，手动=到期多档提醒',
            ),
            const Text('分批到期（里程/积分）：同商户建多个条目、各带到期日'),
          ]),
          // 常见问题
          _section('常见问题', Icons.help_outline, [
            _faq(
              '恢复码丢了怎么办？',
              '已设置恢复码的账户必须提供正确恢复码才能重置密码，请把恢复码保存在设备之外。'
                  '丢失后若仍登录可重新生成（旧码作废）；已登出且丢码则不能通过此流程恢复。'
                  '未设置恢复码的老账户为兼容旧版，仅匹配本机用户名和邮箱即可重置，安全性较弱。'
                  '本流程不会发送邮件验证码，不能证明邮箱所有权；建议登录后设置恢复码。',
            ),
            _faq(
              '提醒不响？',
              '检查：设置中心 → 通知设置已开启；系统通知权限已授予；'
                  'Android 需允许自启动/后台。提醒会在每天 09:00 排程。',
            ),
            _faq(
              '为什么打开 App 不用输密码？',
              '登录一次后，本机会在系统钥匙串里存一个设备令牌，之后冷启动直接进入。'
                  '这样做的代价是：任何能打开这台设备的人也能打开 App 看到权益数据'
                  '（但看不到凭据密码——那层仍需要主密码）。'
                  '如果这台设备会和别人共用，请到「设置 → 安全设置」打开「每次打开需要密码」。',
            ),
            _faq(
              '手机丢了，扫码解锁怎么办？',
              '设备互信已暂停，扫码配对、扫码解锁和设备管理均不可用。'
                  '本版本不会读取或使用历史托管凭据，历史设备记录与托管数据保留、不清除。'
                  '请改用密码登录；忘记密码时依账户是否已设置恢复码按上述本地恢复策略处理。'
                  '安全协议与账户归属隔离尚待重建，暂停并不代表协议已经修复。',
            ),
            _faq('预存卡的钱忘了怎么办？', '首页「💤 沉睡余额」会常驻提醒 60 天未消费的余额；也可给条目加到期日让它进提醒。'),
            _faq(
              '欠费/信用卡怎么管？',
              '用「欠款」条目记欠费（欠多少记多少）、用「信用额度」条目记卡（额度+还款日）——还款日/账单日自动按月提醒。',
            ),
            _faq(
              '权益名称和商户名称有什么区别？',
              '商户=谁发的（山姆）；权益名称=这张卡的显示名，默认=商户+权益类型（山姆储值卡），可自己改。',
            ),
            _faq(
              '条目类型怎么选？',
              '例如，API 预付金额选“余额”，Credits/Token 选“使用额度”。服务权益看服务期限和续费。信用额度填总授信与当前可用额度，欠款看当前待还。',
            ),
            _faq('里程/积分分批到期怎么记？', '同商户下建多个条目、各带自己的到期日（如「11月到期批」「常规批」），到期各自提醒。'),
            _faq(
              'chatgpt 按月自动续费怎么记？',
              '服务权益条目 + 续费周期「按月」+ 自动续费开——到期前 3 天提醒确认，防「忘了自己还在续费」。',
            ),
            _faq(
              '初始总量和当前剩余什么意思？',
              '初始总量=基准（储值/总次数/总额度/原始欠款）；当前剩余=现在还剩多少；下方小字=已用多少。',
            ),
          ]),
          // 应用信息
          _section('应用信息', Icons.info_outline, [
            ListTile(
              dense: true,
              title: const Text('当前版本'),
              subtitle: const Text('v$_version'),
            ),
            const ListTile(
              dense: true,
              title: Text('数据存储'),
              subtitle: Text('全部数据仅存本机（加密数据库），不上传任何服务器'),
            ),
            ListTile(
              dense: true,
              leading: const Icon(Icons.description_outlined, size: 20),
              title: const Text('开源许可'),
              subtitle: const Text('本应用以 MIT 许可发布；第三方组件许可见内页'),
              trailing: const Icon(Icons.chevron_right, size: 18),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => LicensePage(
                    applicationName: 'OmniPass 权益簿',
                    applicationVersion: 'v$_version',
                    applicationLegalese: 'MIT License © 2026 OmniPass',
                  ),
                ),
              ),
            ),
            const ListTile(
              dense: true,
              title: Text('更新日志'),
              subtitle: Text(
                'v1.0.0（内测第一版）：\n'
                '· 权益记录：商户 → 权益 → 条目，余额/次数/时长/积分/里程等\n'
                '· 防遗忘：到期提醒、余额沉睡检查、统计与浪费分析\n'
                '· 多币种：外币按汇率折算成人民币合计\n'
                '· 本机加密：数据库加密，账号密码用设备钥匙保护\n'
                '· 备份与迁移：本机备份、JSON 完整导出（可导回）、CSV 摘要（仅查看）\n'
                '\n如遇问题，请参阅下方反馈说明。',
              ),
            ),
          ]),
          // 隐私说明
          _section('隐私说明', Icons.privacy_tip_outlined, [
            const Text(
              '· 数据本地优先：所有权益数据存于本机加密数据库\n'
              '· 本机账户：登录信息与权益数据仅保存在本机，不验证邮箱所有权，不联网同步\n'
              '· 通知本地排程：提醒由本机发出；退出时尝试清理，失败会提示旧提醒可能保留\n'
              '· 设备互信：扫码配对和手机解锁已暂停，安全协议重建前不开放',
            ),
          ]),
          // 用户反馈
          _section('用户反馈', Icons.mail_outline, [
            if (projectFeedbackEmail.isEmpty)
              const Text('普通问题和建议可到 $feedbackIssues 提交。')
            else
              ListTile(
                dense: true,
                leading: const Icon(Icons.mail_outline),
                title: const Text(projectFeedbackEmail),
                subtitle: const Text('功能建议与问题反馈'),
                trailing: const Icon(Icons.copy, size: 18),
                onTap: () async {
                  await Clipboard.setData(
                    const ClipboardData(text: projectFeedbackEmail),
                  );
                  if (context.mounted) {
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(const SnackBar(content: Text('邮箱已复制')));
                  }
                },
              ),
            const SizedBox(height: 8),
            const Text('请使用虚构数据，勿附真实账目、密码、日志或备份。\n$privateFeedbackNotice'),
          ]),
          const SizedBox(height: 32),
        ],
      ),
    );
  }

  Widget _section(String title, IconData icon, List<Widget> children) {
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: AppTheme.primaryBlue),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _faq(String q, String a) {
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 12),
      expandedAlignment: Alignment.centerLeft,
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      title: Text(q, style: const TextStyle(fontSize: 14)),
      children: [Text(a, style: const TextStyle(fontSize: 13))],
    );
  }
}
