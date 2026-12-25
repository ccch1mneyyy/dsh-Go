// SPDX-License-Identifier: MIT
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'overscroll_forwarder.dart';

/// Text the request already supplied for the person making the decision.
/// Keep the *viewport*, not the text, small. Some cards live in a fixed footer:
/// laying the whole reason out there would push the decision controls offscreen.
class ApprovalExplanation extends StatefulWidget {
  const ApprovalExplanation(this.text, {super.key, this.style});

  final String text;
  final TextStyle? style;

  @override
  State<ApprovalExplanation> createState() => _ApprovalExplanationState();
}

class _ApprovalExplanationState extends State<ApprovalExplanation> {
  final _scroll = ScrollController(keepScrollOffset: false);

  var _revision = 0;

  @override
  void didUpdateWidget(ApprovalExplanation oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A replacement starts at the beginning; do not put its text in a debug key.
    if (oldWidget.text != widget.text) _revision++;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: math.min(120, MediaQuery.sizeOf(context).height * .22)),
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: OverscrollForwarder(
          child: Scrollbar(
            controller: _scroll,
            thumbVisibility: true,
            child: SingleChildScrollView(
              key: ValueKey(_revision),
              controller: _scroll,
              primary: false,
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: Text(widget.text, style: widget.style),
            ),
          ),
        ),
      ),
    );
  }
}
