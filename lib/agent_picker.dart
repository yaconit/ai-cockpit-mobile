import 'package:flutter/material.dart';

import 'agent_api.dart';
import 'agent_status.dart';
import 'theme_colors.dart';

/// 员工选择底部弹框（带搜索 + 左右两栏：左员工列表、右分组导航）。
/// 列表过滤掉正在运行(status==running)的员工，当前绑定项豁免（始终显示打勾）。
/// seed 由调用方传入以保持主题一致。
class AgentPicker extends StatefulWidget {
  final List<AgentInfo> agents;
  final String? currentId;
  final Color seed;
  final Widget Function(AgentInfo, double) avatarBuilder;
  // fullscreen=true：作为整页内容铺满（去掉弹框高度限制/底部键盘 padding/内部标题），
  // 点员工走 onSelect（不进 Navigator.pop）；false=原底部弹框行为（pop 选中项）。
  final bool fullscreen;
  // showSearch=false：不渲染内置搜索框（外层页已有顶部搜索时避免重复）。
  final bool showSearch;
  final void Function(AgentInfo)? onSelect;
  const AgentPicker({
    super.key,
    required this.agents,
    required this.currentId,
    required this.seed,
    required this.avatarBuilder,
    this.fullscreen = false,
    this.showSearch = true,
    this.onSelect,
  });

  @override
  State<AgentPicker> createState() => _AgentPickerState();
}

class _AgentPickerState extends State<AgentPicker> {
  final TextEditingController _q = TextEditingController();
  // null = 全部；_kRunning = 运行中；否则为选中分组名（空串 grp 归到 _kUngrouped）。
  String? _selGrp;
  // 滚动联动高亮：右侧列表滚到哪个分组，左侧对应分组自动高亮（仅「全部」过滤态生效）。
  String? _activeGrp;
  final ScrollController _scroll = ScrollController();
  static const double _rowH = 64;

  static const _kRunning = '__running__';
  static const _kUngrouped = '未分组';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  // 右侧滚动 → 反推当前顶部可见行所属分组 → 左侧联动高亮。过滤态（已点某组）不联动。
  void _onScroll() {
    if (_selGrp != null) return;
    if (!_scroll.hasClients) return;
    final rows = _rows();
    if (rows.isEmpty) return;
    var idx = (_scroll.offset / _rowH).floor();
    if (idx < 0) idx = 0;
    if (idx >= rows.length) idx = rows.length - 1;
    final g = rows[idx].grp;
    if (g != _activeGrp) setState(() => _activeGrp = g);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _q.dispose();
    super.dispose();
  }

  bool _isRunning(AgentInfo a) => a.status.trim().toLowerCase() == 'running';
  bool get _hasRunning => widget.agents.any(_isRunning);

  // 分组名列表（不含「全部」/「运行中」）：非空 grp 去重 + 「未分组」（仅当存在空 grp 员工），按名称排序。
  List<String> _groups() {
    final seen = <String>{};
    final out = <String>[];
    var hasUngrouped = false;
    for (final a in widget.agents) {
      final g = a.grp.trim();
      if (g.isEmpty) {
        hasUngrouped = true;
        continue;
      }
      if (seen.add(g)) out.add(g);
    }
    if (hasUngrouped) out.add(_kUngrouped);
    out.sort(_naturalCompare);
    return out;
  }

  // 自然排序：拆成数字段/非数字段交替，数字段按数值比，非数字段按字典序。
  // 例：2-软件组 < 3-短剧组 < 10-抖音运营组 < 14-文档组。
  static int _naturalCompare(String a, String b) {
    int i = 0, j = 0;
    while (i < a.length && j < b.length) {
      final ca = a.codeUnitAt(i), cb = b.codeUnitAt(j);
      final da = ca >= 0x30 && ca <= 0x39, db = cb >= 0x30 && cb <= 0x39;
      if (da && db) {
        int si = i, sj = j;
        while (i < a.length && a.codeUnitAt(i) >= 0x30 && a.codeUnitAt(i) <= 0x39) i++;
        while (j < b.length && b.codeUnitAt(j) >= 0x30 && b.codeUnitAt(j) <= 0x39) j++;
        final na = int.parse(a.substring(si, i));
        final nb = int.parse(b.substring(sj, j));
        if (na != nb) return na - nb;
      } else if (!da && !db) {
        int si = i, sj = j;
        while (i < a.length && !(a.codeUnitAt(i) >= 0x30 && a.codeUnitAt(i) <= 0x39)) i++;
        while (j < b.length && !(b.codeUnitAt(j) >= 0x30 && b.codeUnitAt(j) <= 0x39)) j++;
        final c = a.substring(si, i).compareTo(b.substring(sj, j));
        if (c != 0) return c;
      } else {
        return da ? -1 : 1; // 数字段在前
      }
    }
    return (a.length - i) - (b.length - j); // 剩余长的在后，短的在前
  }

  List<AgentInfo> _filtered() {
    var list = widget.agents;
    if (_selGrp == _kRunning) {
      list = list.where(_isRunning).toList();
    } else if (_selGrp != null) {
      list = list.where((a) => (a.grp.trim().isEmpty ? _kUngrouped : a.grp.trim()) == _selGrp).toList();
    } else {
      list = list.toList();
    }
    final k = _q.text.trim().toLowerCase();
    if (k.isNotEmpty) {
      list = list
          .where((a) => a.name.toLowerCase().contains(k) || a.roleName.toLowerCase().contains(k))
          .toList();
    }
    // 按分组顺序排序（与左侧栏一致），组内按名称稳定排，保证滚动联动与分组标识对齐。
    final order = <String, int>{};
    final gs = _groups();
    for (var i = 0; i < gs.length; i++) order[gs[i]] = i;
    String grpOf(AgentInfo a) => a.grp.trim().isEmpty ? _kUngrouped : a.grp.trim();
    list.sort((a, b) {
      final c = (order[grpOf(a)] ?? 999).compareTo(order[grpOf(b)] ?? 999);
      if (c != 0) return c;
      return a.name.compareTo(b.name);
    });
    return list;
  }

  // 运行状态徽标（与顶部卡片共用 agentRunBadge 口径）：running→绿点+运行中，idle→灰点+空闲，其余不显示。
  Widget _statusBadge(String status) {
    final b = agentRunBadge(status);
    if (b == null) return const SizedBox.shrink();
    final running = status.trim().toLowerCase() == 'running';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: b.$2, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text(b.$1, style: TextStyle(fontSize: 12, color: running ? b.$2 : Colors.grey.shade500)),
      ],
    );
  }

  // 展平行：分组标题行 + 该组成员行（同组只显一个标题）。滚动联动按展平 index 反推分组。
  // 返回 (kind, label, agent)：kind='h' 为分组标题，kind='a' 为员工行。
  List<_Row> _rows() {
    final list = _filtered();
    final out = <_Row>[];
    String? lastGrp;
    var firstInGrp = 0;
    for (final a in list) {
      final g = a.grp.trim().isEmpty ? _kUngrouped : a.grp.trim();
      if (g != lastGrp) {
        out.add(_Row.header(g));
        lastGrp = g;
        firstInGrp = out.length - 1;
      }
      out.add(_Row.agent(a, g, firstInGrp));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final pal = ThemePalette.of(context);
    final groups = _groups();
    final rows = _rows();

    void pick(AgentInfo a) {
      if (widget.fullscreen) {
        widget.onSelect?.call(a);
      } else {
        Navigator.of(context).pop(a);
      }
    }

    final searchField = !widget.showSearch
        ? const SizedBox.shrink()
        : Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: TextField(
        controller: _q,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          hintText: '搜索昵称或岗位',
          prefixIcon: const Icon(Icons.search, size: 20),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          border: OutlineInputBorder(borderRadius: const BorderRadius.all(Radius.circular(10)), borderSide: BorderSide(color: pal.border)),
          enabledBorder: OutlineInputBorder(borderRadius: const BorderRadius.all(Radius.circular(10)), borderSide: BorderSide(color: pal.border)),
          focusedBorder: OutlineInputBorder(borderRadius: const BorderRadius.all(Radius.circular(10)), borderSide: BorderSide(color: widget.seed)),
        ),
      ),
    );

    final listPane = rows.isEmpty
        ? Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(child: Text('无匹配员工', style: TextStyle(color: Colors.grey.shade500))),
          )
        : ListView.builder(
            controller: _scroll,
            shrinkWrap: true,
            itemExtent: _rowH,
            itemCount: rows.length,
            itemBuilder: (_, i) {
              final r = rows[i];
              if (r.isHeader) {
                return Container(
                  alignment: Alignment.centerLeft,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
                  color: pal.sectionHeaderBg,
                  child: Text(
                    r.label,
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.grey.shade600),
                  ),
                );
              }
              final a = r.agent!;
              final cur = a.id == widget.currentId;
              return Container(
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: pal.divider)),
                ),
                child: ListTile(
                  dense: true,
                  visualDensity: const VisualDensity(vertical: -1),
                  leading: widget.avatarBuilder(a, 40),
                  title: Text(a.name.isEmpty ? a.id : a.name),
                  subtitle: a.roleName.isNotEmpty
                      ? Text(a.roleName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: Colors.grey.shade500))
                      : null,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _statusBadge(a.status),
                      if (cur) ...[
                        const SizedBox(width: 8),
                        Icon(Icons.check, color: widget.seed),
                      ],
                    ],
                  ),
                  onTap: () => pick(a),
                ),
              );
            },
          );

    final groupPane = (groups.length > 1)
        ? Container(
            width: 96,
            decoration: BoxDecoration(
              border: Border(right: BorderSide(color: pal.border)),
            ),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: 4),
              children: [
                _grpTile(context, '全部', _selGrp == null && _activeGrp == null, () => setState(() { _selGrp = null; _activeGrp = null; })),
                for (final g in groups)
                  _grpTile(context, g, _selGrp == g || (_selGrp == null && _activeGrp == g), () => setState(() => _selGrp = g)),
              ],
            ),
          )
        : const SizedBox.shrink();

    final rowPane = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        groupPane,
        Expanded(child: listPane),
      ],
    );

    if (widget.fullscreen) {
      // 整页模式：撑满高度（搜索框 + 列表/分组栏 Expanded），由外层 Scaffold 提供标题栏。
      return SafeArea(
        child: Column(
          children: [
            searchField,
            Expanded(child: rowPane),
          ],
        ),
      );
    }
    // 底部弹框模式：限高 0.7、含标题、键盘 padding。
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.7),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Text('切换对话员工',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: pal.text)),
              ),
              searchField,
              Flexible(child: rowPane),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  Widget _grpTile(BuildContext context, String label, bool selected, VoidCallback onTap) {
    final pal = ThemePalette.of(context);
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 12, 6, 12),
        decoration: BoxDecoration(
          color: selected ? widget.seed.withValues(alpha: 0.08) : null,
          border: Border(right: BorderSide(width: 3, color: selected ? widget.seed : Colors.transparent)),
        ),
        child: Text(
          label,
          textAlign: TextAlign.right,
          style: TextStyle(
            fontSize: 13,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? widget.seed : pal.subText,
          ),
        ),
      ),
    );
  }
}

class _Row {
  final bool isHeader;
  final String label;
  final String grp;
  final AgentInfo? agent;
  _Row.header(this.label) : isHeader = true, grp = label, agent = null;
  _Row.agent(this.agent, this.grp, int _) : isHeader = false, label = '';
}
