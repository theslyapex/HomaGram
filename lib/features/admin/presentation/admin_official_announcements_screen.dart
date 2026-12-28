import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/official_announcement_service.dart';

class AdminOfficialAnnouncementsScreen extends StatefulWidget {
  const AdminOfficialAnnouncementsScreen({super.key});

  @override
  State<AdminOfficialAnnouncementsScreen> createState() => _AdminOfficialAnnouncementsScreenState();
}

class _AdminOfficialAnnouncementsScreenState extends State<AdminOfficialAnnouncementsScreen> {
  List<Map<String, dynamic>> _campaigns = [];
  bool _loading = true;
  bool _admin = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { _loading = true; _error = null; });
    try {
      final admin = await Supabase.instance.client.rpc('is_current_user_admin') == true;
      if (!admin) throw StateError('دسترسی مدیر سامانه لازم است.');
      final campaigns = await OfficialAnnouncementService.loadCampaigns();
      if (!mounted) return;
      setState(() { _admin = true; _campaigns = campaigns; _loading = false; });
    } catch (error) {
      if (!mounted) return;
      setState(() { _error = error.toString(); _loading = false; });
    }
  }

  Future<void> _compose() async {
    final title = TextEditingController();
    final body = TextEditingController();
    final actionUrl = TextEditingController();
    final imageUrl = TextEditingController();
    var priority = 'normal';
    DateTime? scheduledAt;
    final formKey = GlobalKey<FormState>();
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => Padding(
          padding: EdgeInsets.fromLTRB(20, 8, 20, MediaQuery.viewInsetsOf(context).bottom + 20),
          child: Form(
            key: formKey,
            child: SingleChildScrollView(child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('اطلاعیه جدید رسمی', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900)),
                const SizedBox(height: 6),
                const Text('می‌توانید اطلاعیه را به‌صورت پیش‌نویس ذخیره کنید یا برای زمان مشخصی در آینده زمان‌بندی کنید.'),
                const SizedBox(height: 18),
                TextFormField(controller: title, maxLength: 120,
                  decoration: const InputDecoration(labelText: 'عنوان اطلاعیه', border: OutlineInputBorder()),
                  validator: (v) => (v == null || v.trim().length < 3) ? 'عنوان حداقل ۳ حرف باشد.' : null),
                const SizedBox(height: 12),
                TextFormField(controller: body, minLines: 5, maxLines: 9, maxLength: 5000,
                  decoration: const InputDecoration(labelText: 'متن اطلاعیه', alignLabelWithHint: true, border: OutlineInputBorder()),
                  validator: (v) => (v == null || v.trim().length < 3) ? 'متن اطلاعیه را کامل کنید.' : null),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: priority,
                  decoration: const InputDecoration(labelText: 'سطح اهمیت', border: OutlineInputBorder()),
                  items: const [
                    DropdownMenuItem(value: 'normal', child: Text('عادی')),
                    DropdownMenuItem(value: 'important', child: Text('مهم')),
                    DropdownMenuItem(value: 'urgent', child: Text('فوری')),
                  ],
                  onChanged: (v) => setSheetState(() => priority = v ?? 'normal'),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () async {
                    final now = DateTime.now();
                    final initial = scheduledAt ?? now.add(const Duration(minutes: 10));
                    final date = await showDatePicker(
                      context: context,
                      initialDate: initial,
                      firstDate: DateTime(now.year, now.month, now.day),
                      lastDate: now.add(const Duration(days: 365)),
                    );
                    if (date == null || !context.mounted) return;
                    final time = await showTimePicker(
                      context: context,
                      initialTime: TimeOfDay.fromDateTime(initial),
                    );
                    if (time == null || !context.mounted) return;
                    final selected = DateTime(date.year, date.month, date.day, time.hour, time.minute);
                    if (!selected.isAfter(DateTime.now())) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('زمان انتشار باید در آینده باشد.')),
                      );
                      return;
                    }
                    setSheetState(() => scheduledAt = selected);
                  },
                  icon: const Icon(Icons.schedule_rounded),
                  label: Text(scheduledAt == null
                    ? 'زمان‌بندی انتشار (اختیاری)'
                    : 'انتشار: ${MaterialLocalizations.of(context).formatMediumDate(scheduledAt!)}، ${TimeOfDay.fromDateTime(scheduledAt!).format(context)}'),
                ),
                if (scheduledAt != null)
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton.icon(
                      onPressed: () => setSheetState(() => scheduledAt = null),
                      icon: const Icon(Icons.close_rounded, size: 16),
                      label: const Text('حذف زمان‌بندی؛ ذخیره به‌صورت پیش‌نویس'),
                    ),
                  ),
                const SizedBox(height: 12),
                TextFormField(controller: imageUrl, keyboardType: TextInputType.url,
                  decoration: const InputDecoration(labelText: 'نشانی تصویر (اختیاری)', hintText: 'https://...', border: OutlineInputBorder()),
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return null;
                    final uri = Uri.tryParse(v.trim());
                    return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty
                      ? null : 'نشانی تصویر باید HTTPS معتبر باشد.';
                  }),
                const SizedBox(height: 12),
                TextFormField(controller: actionUrl, keyboardType: TextInputType.url,
                  decoration: const InputDecoration(labelText: 'لینک اقدام (اختیاری)', hintText: 'https://...', border: OutlineInputBorder()),
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return null;
                    final uri = Uri.tryParse(v.trim());
                    return uri != null && (uri.scheme == 'https' || uri.scheme == 'http') && uri.host.isNotEmpty
                      ? null : 'لینک معتبر http یا https وارد کنید.';
                  }),
                const SizedBox(height: 18),
                FilledButton.icon(
                  onPressed: () {
                    if (formKey.currentState?.validate() != true) return;
                    Navigator.pop(sheetContext, true);
                  },
                  icon: const Icon(Icons.save_outlined), label: Text(scheduledAt == null ? 'ذخیره پیش‌نویس' : 'ذخیره و زمان‌بندی')),
              ],
            )),
          ),
        ),
      ),
    );
    if (saved == true) {
      try {
        await OfficialAnnouncementService.saveDraft(
          title: title.text, body: body.text, priority: priority, actionUrl: actionUrl.text, imageUrl: imageUrl.text, scheduledAt: scheduledAt);
        await _load();
        if (mounted) _toast(scheduledAt == null ? 'پیش‌نویس ذخیره شد.' : 'اطلاعیه برای زمان انتخاب‌شده زمان‌بندی شد.');
      } catch (error) {
        if (mounted) _toast('ذخیره پیش‌نویس ناموفق بود: $error');
      }
    }
    title.dispose(); body.dispose(); actionUrl.dispose(); imageUrl.dispose();
  }

  Future<void> _publish(Map<String, dynamic> campaign) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('ارسال اطلاعیه رسمی؟'),
        content: Text('«${campaign['title']}» برای تمام اعضای فعال کانال رسمی در مرکز اعلان‌ها ثبت می‌شود. این عملیات قابل بازگشت نیست.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('انصراف')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('تأیید و ارسال')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final result = await OfficialAnnouncementService.publish(campaign['id'].toString());
      await _load();
      if (mounted) _toast('اعلان برای ${result['recipients'] ?? 0} کاربر در صف ثبت شد.');
    } catch (error) {
      if (mounted) _toast('ارسال انجام نشد: $error');
    }
  }

  Future<void> _cancelScheduled(Map<String, dynamic> campaign) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('لغو زمان‌بندی؟'),
        content: Text('زمان‌بندی اطلاعیه «${campaign['title']}» لغو و به وضعیت لغوشده منتقل شود؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('بازگشت')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('لغو زمان‌بندی')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await OfficialAnnouncementService.cancelScheduled(campaign['id'].toString());
      await _load();
      if (mounted) _toast('زمان‌بندی اطلاعیه لغو شد.');
    } catch (error) {
      if (mounted) _toast('لغو زمان‌بندی ناموفق بود: $error');
    }
  }

  Future<void> _showMetrics(Map<String, dynamic> campaign) async {
    try {
      final metrics = await OfficialAnnouncementService.loadCampaignMetrics(campaign['id'].toString());
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('آمار اطلاعیه'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(campaign['title']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 14),
            _MetricLine(label: 'اعضای هدف', value: metrics['recipients'] ?? 0),
            _MetricLine(label: 'خوانده‌شده', value: metrics['read'] ?? 0),
            _MetricLine(label: 'خوانده‌نشده', value: metrics['unread'] ?? 0),
          ]),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('بستن'))],
        ),
      );
    } catch (error) {
      if (mounted) _toast('دریافت آمار ناموفق بود: $error');
    }
  }

  void _toast(String message) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

  Color _priorityColor(String value) => switch (value) {
    'urgent' => Colors.red,
    'important' => Colors.orange,
    _ => Colors.blueGrey,
  };

  String _statusLabel(String value) => switch (value) {
    'published' => 'منتشرشده',
    'scheduled' => 'زمان‌بندی‌شده',
    'cancelled' => 'لغوشده',
    _ => 'پیش‌نویس',
  };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: _admin ? FloatingActionButton.extended(
        onPressed: _compose, icon: const Icon(Icons.add_rounded), label: const Text('اطلاعیه جدید')) : null,
      body: RefreshIndicator(
        onRefresh: _load,
        child: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
            ? ListView(physics: const AlwaysScrollableScrollPhysics(), children: [
                const SizedBox(height: 100), const Icon(Icons.lock_outline_rounded, size: 48),
                Center(child: Padding(padding: const EdgeInsets.all(16), child: Text('دسترسی یا بارگذاری ناموفق بود\n$_error', textAlign: TextAlign.center))),
                Center(child: TextButton(onPressed: _load, child: const Text('تلاش مجدد'))),
              ])
            : ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
                children: [
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(22),
                      gradient: const LinearGradient(colors: [Color(0xFF10243D), Color(0xFF176B87)]),
                    ),
                    child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Row(children: [
                        Icon(Icons.verified_rounded, color: Color(0xFF67C5FF)),
                        SizedBox(width: 8),
                        Text('HomaGram Official', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)),
                      ]),
                      SizedBox(height: 14),
                      Text('مرکز اطلاع‌رسانی رسمی', style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900)),
                      SizedBox(height: 6),
                      Text('مدیریت اطلاعیه‌های مهم، فوری و عمومی برای اعضای کانال رسمی.', style: TextStyle(color: Colors.white70, height: 1.7)),
                    ]),
                  ),
                  const SizedBox(height: 18),
                  Row(children: [
                    _Metric(value: '${_campaigns.length}', label: 'کل اطلاعیه‌ها'),
                    const SizedBox(width: 10),
                    _Metric(value: '${_campaigns.where((c) => c['status'] == 'published').length}', label: 'منتشرشده'),
                    const SizedBox(width: 10),
                    _Metric(value: '${_campaigns.where((c) => c['status'] == 'draft').length}', label: 'پیش‌نویس'),
                  ]),
                  const SizedBox(height: 20),
                  const Text('تاریخچه اطلاعیه‌ها', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 10),
                  if (_campaigns.isEmpty)
                    const Padding(padding: EdgeInsets.symmetric(vertical: 50), child: Center(child: Text('هنوز اطلاعیه‌ای ثبت نشده است.')))
                  else
                    ..._campaigns.map((campaign) {
                      final priority = campaign['priority']?.toString() ?? 'normal';
                      final status = campaign['status']?.toString() ?? 'draft';
                      final published = status == 'published';
                      return Card(
                        margin: const EdgeInsets.only(bottom: 10),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Row(children: [
                              Container(width: 9, height: 9, decoration: BoxDecoration(color: _priorityColor(priority), shape: BoxShape.circle)),
                              const SizedBox(width: 8),
                              Expanded(child: Text(campaign['title']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.w800))),
                              Text(_statusLabel(status), style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w700)),
                            ]),
                            const SizedBox(height: 8),
                            Text(campaign['body']?.toString() ?? '', maxLines: 3, overflow: TextOverflow.ellipsis,
                              style: TextStyle(height: 1.6, color: Theme.of(context).colorScheme.onSurfaceVariant)),
                            if (status == 'scheduled' && campaign['scheduled_at'] != null) ...[
                              const SizedBox(height: 6),
                              Builder(builder: (context) {
                                final scheduled = DateTime.parse(campaign['scheduled_at'].toString()).toLocal();
                                return Row(children: [
                                  Icon(Icons.schedule_rounded, size: 15, color: Theme.of(context).colorScheme.primary),
                                  const SizedBox(width: 6),
                                  Text(
                                    'انتشار در ${MaterialLocalizations.of(context).formatMediumDate(scheduled)}، ${TimeOfDay.fromDateTime(scheduled).format(context)}',
                                    style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.primary, fontWeight: FontWeight.w700),
                                  ),
                                ]);
                              }),
                            ],
                            const SizedBox(height: 12),
                            Row(children: [
                              Icon(Icons.people_alt_outlined, size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
                              const SizedBox(width: 5),
                              Text('${campaign['recipient_count'] ?? 0} دریافت‌کننده', style: const TextStyle(fontSize: 12)),
                              const Spacer(),
                              if (published)
                                IconButton(
                                  tooltip: 'مشاهده آمار',
                                  onPressed: () => _showMetrics(campaign),
                                  icon: const Icon(Icons.analytics_outlined),
                                ),
                              if (status == 'scheduled')
                                IconButton(tooltip: 'لغو زمان‌بندی', onPressed: () => _cancelScheduled(campaign), icon: const Icon(Icons.event_busy_outlined)),
                              if (!published && status != 'cancelled' && status != 'scheduled')
                                TextButton.icon(onPressed: () => _publish(campaign),
                                  icon: const Icon(Icons.campaign_outlined), label: const Text('ارسال فوری')),
                            ]),
                          ]),
                        ),
                      );
                    }),
                ],
              ),
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.value, required this.label});
  final String value, label;
  @override
  Widget build(BuildContext context) => Expanded(child: Container(
    padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
    decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(16)),
    child: Column(children: [
      Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900)),
      const SizedBox(height: 4),
      Text(label, style: const TextStyle(fontSize: 11), textAlign: TextAlign.center),
    ]),
  ));
}

class _MetricLine extends StatelessWidget {
  const _MetricLine({required this.label, required this.value});
  final String label;
  final int value;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(children: [
      Expanded(child: Text(label)),
      Text(value.toString(), style: const TextStyle(fontWeight: FontWeight.w900)),
    ]),
  );
}
