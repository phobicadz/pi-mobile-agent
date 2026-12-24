import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/pi_models.dart';
import '../providers/pi_view_model.dart';
import '../utils/responsive.dart';

class ModelSelector extends StatefulWidget {
  const ModelSelector({super.key});

  @override
  State<ModelSelector> createState() => _ModelSelectorState();
}

class _ModelSelectorState extends State<ModelSelector> {
  String? _selectedModel;

  @override
  Widget build(BuildContext context) {
    // The dropdown is rebuilt only when the model list or the selected model
    // actually changes. A plain Consumer here rebuilt every model row on every
    // streamed token, while the chat was also re-rendering.
    return Selector<PiViewModel, String>(
      selector: (_, viewModel) => [
        viewModel.state?.currentModel ?? '',
        viewModel.state?.currentModelProvider ?? '',
        for (final model in viewModel.availableModels)
          '${model.id}:${model.name}:${model.provider}',
      ].join('|'),
      builder: (context, _, __) {
        final viewModel = context.read<PiViewModel>();
        if (viewModel.availableModels.isEmpty) {
          return const Text('Loading models...');
        }

        final models = viewModel.availableModels;
        final state = viewModel.state;
        final currentModel = state?.currentModel;

        // Pi can be running a model it never offered - a model its provider
        // stopped making available, for one, which is exactly the state that
        // makes every prompt fail. DropdownButton asserts that its value is one
        // of its items, so a current model missing from the list used to take
        // the whole input area down with it. Show it, marked as not offered, so
        // what is live is visible and one tap gets off it.
        final listed = List<PiModel>.from(models);
        if (currentModel != null &&
            !listed.any((model) => model.id == currentModel)) {
          listed.insert(
            0,
            PiModel(
              id: currentModel,
              name: '$currentModel (not offered)',
              provider: state?.currentModelProvider ?? '',
              available: false,
            ),
          );
        }

        if (listed.isEmpty) {
          return const Text('Loading models...');
        }

        final remembered = _selectedModel;
        final value =
            remembered != null && listed.any((model) => model.id == remembered)
                ? remembered
                : (currentModel != null &&
                        listed.any((model) => model.id == currentModel)
                    ? currentModel
                    : null);

        // Responsive sizing: more compact on phones, more spacious on tablets/desktops
        final screenSize = ResponsiveSizes.getScreenSize(
            MediaQuery.of(context).size.width);
        final isCompactMode = screenSize == ScreenSize.phone;
        final menuMaxHeight = isCompactMode ? 300.0 : 400.0;

        final colorScheme = Theme.of(context).colorScheme;

        // Closed, this is one line under the title: which model is answering, and
        // that it can be changed. The menu it opens is where there is room for
        // the provider and what the model accepts, so it is given its own width
        // instead of the width of a name.
        return DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            isDense: true,
            isExpanded: true,
            // Part of the tap target, which a line of small text alone is not.
            padding: const EdgeInsets.symmetric(vertical: 3),
            // The arrow is drawn beside the name instead: the button's own one is
            // pinned to the far end of the header, away from what it opens.
            icon: const SizedBox.shrink(),
            borderRadius: BorderRadius.circular(12),
            hint: const Text('Select a model'),
            value: value,
            menuWidth: math.min(360, MediaQuery.sizeOf(context).width - 32),
            menuMaxHeight: menuMaxHeight,
            selectedItemBuilder: (context) => [
              for (final model in listed)
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        model.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: model.available
                                  ? colorScheme.onSurfaceVariant
                                  : colorScheme.error,
                            ),
                      ),
                    ),
                    Icon(Icons.expand_more,
                        size: 16, color: colorScheme.onSurfaceVariant),
                  ],
                ),
            ],
            items: listed.map((model) {
              final offered = model.available;
              return DropdownMenuItem(
                value: model.id,
                child: Row(
                  children: [
                    Icon(
                      offered ? Icons.model_training : Icons.error_outline,
                      size: 16,
                      // The theme's own error colour, so "this model is not
                      // offered" is the same red as every other failure the app
                      // reports.
                      color: offered ? null : colorScheme.error,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            model.name,
                            maxLines: isCompactMode ? 1 : 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: isCompactMode ? 13 : 14,
                            ),
                          ),
                          Text(
                            model.provider,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                  fontSize: isCompactMode ? 11 : 12,
                                ),
                          ),
                        ],
                      ),
                    ),
                    // Which models can be sent a photo, marked where the choice
                    // is actually made. Pi reports this on every model it offers
                    // (`input`), so it is not a guess from the model's name.
                    if (model.acceptsImages)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: Icon(
                          Icons.image_outlined,
                          size: 15,
                          // Muted on purpose: it is a fact about the model, not
                          // something to act on.
                          color: colorScheme.onSurfaceVariant,
                          semanticLabel: 'accepts images',
                        ),
                      ),
                  ],
                ),
              );
            }).toList(),
            onChanged: (modelId) {
              if (modelId == null) return;
              PiModel? chosen;
              for (final model in listed) {
                if (model.id == modelId) {
                  chosen = model;
                  break;
                }
              }
              if (chosen == null) return;
              setState(() => _selectedModel = modelId);
              viewModel.selectModel(chosen);
            },
          ),
        );
      },
    );
  }
}
