import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/pi_models.dart';
import '../providers/pi_view_model.dart';
import '../utils/code_highlight.dart';
import '../utils/toast.dart';
import '../utils/tool_step.dart' show baseName;
import 'file_viewer.dart';
import 'github_clone_dialog.dart';
import 'pane_header.dart';

/// Browse and view files, and choose the directory Pi works in.
class FileBrowser extends StatefulWidget {
  /// Whether this pane is the one being looked at. Coming back to it lists the
  /// directory again: Pi has usually changed something in the meantime.
  final bool active;

  /// Pi has been moved to another directory, which starts a fresh conversation
  /// there.
  final VoidCallback? onDirectorySet;

  /// Passed straight to the viewer, which is where lines get selected. The
  /// prompt field is not this widget's to write in, so the handing over goes on
  /// up to whoever put this pane on screen.
  final void Function(String reference)? onUseInPrompt;

  const FileBrowser({
    super.key,
    this.active = true,
    this.onDirectorySet,
    this.onUseInPrompt,
  });

  @override
  State<FileBrowser> createState() => _FileBrowserState();
}

class _FileBrowserState extends State<FileBrowser> {
  FileListing? _listing;
  bool _loading = true;
  String? _error;
  bool _applying = false;

  /// Which listing was asked for last. Two quick taps are two requests, and the
  /// first answer arriving second must not win.
  int _request = 0;

  @override
  void initState() {
    super.initState();
    // Not straight away: this is mounted while the framework is building, and
    // the first thing _browse does is tell the view model it is loading - which
    // marks the provider above this widget dirty in the middle of a build.
    WidgetsBinding.instance.addPostFrameCallback((_) => _browse(null));
  }

  @override
  void didUpdateWidget(FileBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _browse(_listing?.path));
    }
  }

  Future<void> _browse(String? path) async {
    if (!mounted) return;
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });

    final vm = context.read<PiViewModel>();

    try {
      final listing = await vm.listFiles(path: path);
      if (!mounted || request != _request) return;
      setState(() {
        _loading = false;
        // A directory that could not be read leaves the one that could on
        // screen, with the reason above it.
        if (listing == null) {
          _error = vm.error ?? 'Could not list that directory.';
        } else {
          _listing = listing;
        }
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _openFile(DirEntry entry) async {
    if (entry.isDirectory == true) {
      _browse(entry.path);
    } else {
      showDialog(
        context: context,
        builder: (context) => FileViewer(
          filePath: entry.path,
          fileName: entry.name,
          onUseInPrompt: widget.onUseInPrompt,
        ),
      );
    }
  }

  Future<void> _setWorkingDirectory() async {
    final listing = _listing;
    if (listing == null) return;

    setState(() => _applying = true);
    final vm = context.read<PiViewModel>();
    // Held from before the wait: this pane belongs to the working directory, so
    // changing that replaces it before the answer comes back.
    final onDirectorySet = widget.onDirectorySet;
    final ok = await vm.setWorkingDirectory(listing.path);
    if (ok) onDirectorySet?.call();
    if (!mounted) return;
    if (ok) {
      setState(() => _applying = false);
    } else {
      setState(() {
        _applying = false;
        _error = vm.error ?? 'Could not change the working directory.';
      });
    }
  }

  /// Clone one of the user's GitHub repositories into the directory being shown.
  ///
  /// Then go into it. The reason a person clones a repository here is to work on
  /// it, and the pane is now sitting in it with "Set as working directory" one
  /// tap away — which is the whole flow, and also the clearest possible proof
  /// that the clone worked.
  Future<void> _cloneFromGitHub() async {
    final listing = _listing;
    if (listing == null || _loading || _applying) return;

    final vm = context.read<PiViewModel>();
    final cloned = await showDialog<String>(
      context: context,
      builder: (dialogContext) => GitHubCloneDialog(
        viewModel: vm,
        intoPath: listing.path,
      ),
    );

    if (cloned == null || cloned.isEmpty || !mounted) return;
    showToast(context, 'Cloned ${baseName(cloned)}');
    _browse(cloned);
  }

  Future<void> _showCreateFolderDialog() async {
    final listing = _listing;
    if (listing == null || _loading) return;

    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('New Folder'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            labelText: 'Folder name',
            hintText: 'Create inside ${listing.path}',
          ),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('Create'),
          ),
        ],
      ),
    );

    final trimmed = name?.trim() ?? '';
    if (trimmed.isEmpty || !mounted) return;

    setState(() => _loading = true);
    final vm = context.read<PiViewModel>();
    final created = await vm.createDirectory(name: trimmed, path: listing.path);
    if (!mounted) return;
    if (created == null) {
      setState(() {
        _loading = false;
        _error = vm.error ?? 'Could not create folder.';
      });
    } else {
      // Refresh the current listing so the new folder appears.
      _browse(listing.path);
    }
  }

  String _formatFileSize(int? bytes) {
    if (bytes == null) return '-';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  IconData _getFileIcon(DirEntry entry) {
    if (entry.isDirectory == true) return Icons.folder;

    // Same detection the viewer colours with, so the icon in the list and the
    // colouring in the viewer cannot disagree about what a file is.
    final language = languageForPath(entry.path);
    switch (language) {
      case 'javascript':
      case 'typescript':
      case 'dart':
      case 'python':
      case 'go':
      case 'rust':
      case 'java':
      case 'csharp':
      case 'c++':
      case 'php':
      case 'ruby':
      case 'shell':
        return Icons.code;
      case 'json':
      case 'yaml':
      case 'ini':
      case 'properties':
        return Icons.data_object;
      case 'xml':
        return Icons.language;
      case 'css':
        return Icons.palette;
      case 'sql':
        return Icons.storage;
      case 'dockerfile':
      case 'makefile':
        return Icons.settings;
      case 'diff':
        return Icons.compare;
      default:
        break;
    }

    final name = entry.name.toLowerCase();
    if (name.endsWith('.txt') ||
        name.endsWith('.md') ||
        name.endsWith('.log')) {
      return Icons.description;
    }
    if (name.endsWith('.jpg') ||
        name.endsWith('.jpeg') ||
        name.endsWith('.png') ||
        name.endsWith('.gif') ||
        name.endsWith('.webp') ||
        name.endsWith('.svg')) {
      return Icons.image;
    }

    return Icons.insert_drive_file;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final listing = _listing;
    final busy = _loading || _applying;
    final parent = listing?.parent;
    final piIsHere = listing != null && listing.path == listing.current;

    return Column(
      children: [
        PaneHeader(
          title: listing == null ? 'Files' : baseName(listing.path),
          titleTooltip: listing?.path,
          subtitle: parent == null ? null : Text(parent),
          actions: [
            if (busy)
              const Padding(
                padding: EdgeInsets.all(14),
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else
              IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: 'Refresh',
                onPressed: () => _browse(listing?.path),
              ),
            IconButton(
              icon: const Icon(Icons.cloud_download_outlined),
              // Said "clone" rather than "download": the clone keeps the
              // repository's history and remote, which is the point.
              tooltip: 'Clone from GitHub',
              onPressed: listing == null || busy ? null : _cloneFromGitHub,
            ),
            IconButton(
              icon: const Icon(Icons.create_new_folder_outlined),
              tooltip: 'New folder',
              onPressed:
                  listing == null || busy ? null : _showCreateFolderDialog,
            ),
          ],
        ),
        if (_error != null)
          Container(
            width: double.infinity,
            color: scheme.errorContainer,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Text(
              _error!,
              style: TextStyle(color: scheme.onErrorContainer, fontSize: 13),
            ),
          ),
        if (listing != null) ...[
          if (listing.recent.isNotEmpty || listing.roots.isNotEmpty)
            _shortcuts(listing),
          Expanded(child: _entries(listing)),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            child: piIsHere
                ? Row(
                    children: [
                      Icon(Icons.check,
                          size: 18, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Pi is working in this folder',
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ],
                  )
                : SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: busy ? null : _setWorkingDirectory,
                      child: Text(
                          _applying ? 'Switching…' : 'Set as working directory'),
                    ),
                  ),
          ),
        ],
      ],
    );
  }

  /// The ways to somewhere else that are not up or down from here: directories
  /// worked in lately, then the roots.
  Widget _shortcuts(FileListing listing) {
    Widget chip(IconData icon, String label, String path) => Padding(
          padding: const EdgeInsets.only(right: 6),
          child: ActionChip(
            avatar: Icon(icon, size: 16),
            label: Text(label),
            tooltip: path,
            onPressed: listing.path == path ? null : () => _browse(path),
          ),
        );

    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          for (final path in listing.recent)
            chip(Icons.history, baseName(path), path),
          for (final root in listing.roots)
            chip(Icons.storage, root.name, root.path),
        ],
      ),
    );
  }

  Widget _entries(FileListing listing) {
    final scheme = Theme.of(context).colorScheme;
    final parent = listing.parent;
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      children: [
        if (parent != null)
          ListTile(
            dense: true,
            shape: shape,
            leading: const Icon(Icons.arrow_upward, size: 20),
            title: Text('Up to ${baseName(parent)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14)),
            onTap: () => _browse(parent),
          ),
        if (listing.entries.isEmpty)
          const Padding(
            padding: EdgeInsets.all(32),
            child: Center(child: Text('This directory is empty')),
          ),
        for (final entry in listing.entries)
          ListTile(
            dense: true,
            shape: shape,
            leading: Icon(
              _getFileIcon(entry),
              size: 20,
              color: entry.isDirectory == true
                  ? scheme.primary
                  : scheme.onSurfaceVariant,
            ),
            title: Text(
              entry.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 14),
            ),
            trailing: entry.isDirectory == true
                ? const Icon(Icons.chevron_right, size: 18)
                : Text(
                    _formatFileSize(entry.size),
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
            onTap: () => _openFile(entry),
          ),
      ],
    );
  }
}
