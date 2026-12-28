import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class AdminConversationModerationScreen extends StatefulWidget {
  const AdminConversationModerationScreen({super.key});

  @override
  State<AdminConversationModerationScreen> createState() =>
      _AdminConversationModerationScreenState();
}

class _AdminConversationModerationScreenState
    extends State<AdminConversationModerationScreen> {
  final _client = Supabase.instance.client;
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _conversations = [];
  List<Map<String, dynamic>> _cases = [];
  String _caseFilter = 'open';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        _client.rpc('admin_list_conversation_index', params: {
          'p_limit': 100,
          'p_offset': 0,
        }),
        _client.rpc('admin_list_moderation_cases', params: {
          'p_status': _caseFilter == 'all' ? null : _caseFilter,
          'p_limit': 100,
          'p_offset': 0,
        }),
      ]);
      if (!mounted) return;
      setState(() {
        _conversations = _asRows(results[0]);
        _cases = _asRows(results[1]);
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'امکان دریافت اطلاعات نظارت وجود ندارد. ممکن است قابلیت هنوز در سرور فعال نشده باشد.';
        _loading = false;
      });
    }
  }

  List<Map<String, dynamic>> _asRows(dynamic value) {
    if (value is! List) return [];
    return value.map((row) => Map<String, dynamic>.from(row as Map)).toList();
  }

  Future<void> _decide(Map<String, dynamic> item, bool approve) async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(approve ? 'تأیید دسترسی موردی' : 'رد درخواست دسترسی'),
        content: TextField(
          controller: controller,
          minLines: 3,
          maxLines: 5,
          decoration: const InputDecoration(
            labelText: 'دلیل تصمیم (حداقل ۲۰ نویسه)',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('ثبت تصمیم'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (reason == null || reason.trim().length < 20) return;
    try {
      await _client.rpc('admin_decide_moderation_case', params: {
        'p_case_id': item['case_id'],
        'p_approve': approve,
        'p_reason': reason.trim(),
      });
      await _load();
    } catch (_) {
      _snack('ثبت تصمیم انجام نشد. بررسی کنید که تأییدکننده، ایجادکننده پرونده نباشد.');
    }
  }

  Future<void> _readMessages(Map<String, dynamic> item) async {
    try {
      final result = await _client.rpc('admin_read_case_messages', params: {
        'p_case_id': item['case_id'],
        'p_limit': 100,
        'p_offset': 0,
      });
      final rows = _asRows(result);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('پیام‌های پرونده تأییدشده'),
          content: SizedBox(
            width: 560,
            child: rows.isEmpty
                ? const Text('پیامی برای نمایش وجود ندارد.')
                : ListView.separated(
                    shrinkWrap: true,
                    itemCount: rows.length,
                    separatorBuilder: (_, __) => const Divider(),
                    itemBuilder: (context, index) {
                      final message = rows[index];
                      final name = (message['display_name'] ??
                              message['username'] ??
                              'کاربر')
                          .toString();
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(name,
                              style:
                                  const TextStyle(fontWeight: FontWeight.w800)),
                          const SizedBox(height: 4),
                          SelectableText(
                              (message['body'] ?? '[محتوای بدون متن]').toString()),
                          const SizedBox(height: 3),
                          Text(message['created_at']?.toString() ?? '',
                              style: Theme.of(context).textTheme.labelSmall),
                        ],
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('بستن')),
          ],
        ),
      );
    } catch (_) {
      _snack('دسترسی به پیام‌ها مجاز نیست؛ پرونده باید تأییدشده و فعال باشد و شما عضو مجاز آن باشید.');
    }
  }

  Future<void> _closeCase(Map<String, dynamic> item) async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('بستن پرونده نظارتی'),
        content: TextField(
          controller: controller,
          minLines: 2,
          maxLines: 4,
          decoration: const InputDecoration(
            labelText: 'دلیل بستن پرونده',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('انصراف')),
          FilledButton(
              onPressed: () => Navigator.pop(context, controller.text.trim()),
              child: const Text('بستن پرونده')),
        ],
      ),
    );
    controller.dispose();
    if (reason == null || reason.length < 15) return;
    try {
      await _client.rpc('admin_close_moderation_case', params: {
        'p_case_id': item['case_id'],
        'p_reason': reason,
      });
      await _load();
    } catch (_) {
      _snack('بستن پرونده انجام نشد؛ فقط مدیران مجاز پرونده می‌توانند آن را ببندند.');
    }
  }

  void _snack(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  String _date(dynamic value) {
    final date = DateTime.tryParse(value?.toString() ?? '');
    if (date == null) return 'نامشخص';
    final local = date.toLocal();
    return '${local.year}/${local.month.toString().padLeft(2, '0')}/${local.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.shield_outlined, size: 46),
              const SizedBox(height: 12),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton.tonal(
                  onPressed: _load, child: const Text('تلاش مجدد')),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          const Text('فهرست گفتگوها',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
          const SizedBox(height: 5),
          const Text(
            'این فهرست فقط اطلاعات مدیریتی و آماری گفتگوها را نشان می‌دهد؛ متن پیام‌های خصوصی در این بخش قابل مشاهده نیست.',
            style: TextStyle(height: 1.6),
          ),
          const SizedBox(height: 10),
          if (_conversations.isEmpty)
            const Card(
                child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('گفتگویی برای نمایش وجود ندارد.')))
          else
            ..._conversations.map((conversation) {
              final participants =
                  (conversation['participant_labels'] as List? ?? const [])
                      .map((value) => value.toString())
                      .join('، ');
              return Card(
                child: ListTile(
                  leading: const CircleAvatar(
                      child: Icon(Icons.forum_outlined)),
                  title: Text(
                    (conversation['title']?.toString().trim().isNotEmpty ==
                            true)
                        ? conversation['title'].toString()
                        : (conversation['kind'] == 'direct'
                            ? 'گفتگوی خصوصی'
                            : 'گروه / کانال'),
                  ),
                  subtitle: Text(
                    'اعضا: ${conversation['member_count'] ?? 0}  •  پیام‌ها: ${conversation['message_count'] ?? 0}\n$participants',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  isThreeLine: true,
                  trailing: Text(_date(conversation['last_activity_at']),
                      style: Theme.of(context).textTheme.labelSmall),
                ),
              );
            }),
          const SizedBox(height: 20),
          Row(
            children: [
              const Expanded(
                child: Text('پرونده‌های نظارتی',
                    style:
                        TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
              ),
              DropdownButton<String>(
                value: _caseFilter,
                items: const [
                  DropdownMenuItem(value: 'open', child: Text('در انتظار')),
                  DropdownMenuItem(value: 'approved', child: Text('تأییدشده')),
                  DropdownMenuItem(value: 'denied', child: Text('ردشده')),
                  DropdownMenuItem(value: 'closed', child: Text('بسته‌شده')),
                  DropdownMenuItem(value: 'all', child: Text('همه')),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() => _caseFilter = value);
                  _load();
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_cases.isEmpty)
            const Card(
                child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('پرونده‌ای در این وضعیت وجود ندارد.')))
          else
            ..._cases.map((item) {
              final status = item['status']?.toString() ?? 'open';
              final creator = item['creator_username']?.toString() ?? 'مدیر';
              final approver = item['approver_username']?.toString();
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(13),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              item['category']?.toString() ?? 'سایر',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w900),
                            ),
                          ),
                          Chip(label: Text(_status(status))),
                        ],
                      ),
                      Text(item['reason']?.toString() ?? ''),
                      const SizedBox(height: 6),
                      Text('ایجادکننده: $creator'),
                      if (approver != null)
                        Text('تأییدکننده: $approver'),
                      Text('ثبت: ${_date(item['created_at'])}'),
                      if (status == 'open') ...[
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          children: [
                            FilledButton.tonalIcon(
                              onPressed: () => _decide(item, true),
                              icon: const Icon(Icons.verified_outlined),
                              label: const Text('تأیید دسترسی'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => _decide(item, false),
                              icon: const Icon(Icons.block_outlined),
                              label: const Text('رد درخواست'),
                            ),
                          ],
                        ),
                      ],
                      if (status == 'approved') ...[
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed: () => _readMessages(item),
                              icon: const Icon(Icons.lock_open_outlined),
                              label: const Text('مشاهده پیام‌های پرونده'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => _closeCase(item),
                              icon: const Icon(Icons.lock_outline),
                              label: const Text('بستن دسترسی'),
                            ),
                          ],
                        ),
                      ],
                      if (status == 'open')
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: TextButton.icon(
                            onPressed: () => _closeCase(item),
                            icon: const Icon(Icons.close_rounded),
                            label: const Text('بستن پرونده'),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            }),
          const SizedBox(height: 20),
          const Text(
            'تمام مشاهده‌های محتوای خصوصی فقط از مسیر پرونده تأییدشده، برای مدیران مجاز و در بازه محدود انجام می‌شود و در گزارش دسترسی ثبت خواهد شد.',
            style: TextStyle(fontSize: 12, height: 1.6),
          ),
        ],
      ),
    );
  }

  String _status(String status) => switch (status) {
        'open' => 'در انتظار تأیید',
        'approved' => 'تأییدشده',
        'denied' => 'ردشده',
        'closed' => 'بسته‌شده',
        _ => status,
      };
}
