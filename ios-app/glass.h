// iOS's Liquid Glass, or its older blur before iOS 26.

#pragma once

#import <UIKit/UIKit.h>

// A pane to put views on, in its contentView. A radius below zero makes a capsule.
inline UIVisualEffectView* GlassPane(CGFloat radius, UIColor* tint) {
  if (@available(iOS 26.0, *)) {
    UIGlassEffect* effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
    effect.tintColor = tint;
    UIVisualEffectView* pane = [[UIVisualEffectView alloc] initWithEffect:effect];
    pane.cornerConfiguration = radius < 0
        ? [UICornerConfiguration capsuleConfiguration]
        : [UICornerConfiguration configurationWithUniformRadius:[UICornerRadius fixedRadius:radius]];
    return pane;
  }
  UIVisualEffectView* pane = [[UIVisualEffectView alloc]
      initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark]];
  pane.contentView.backgroundColor = tint;
  pane.layer.cornerRadius = radius < 0 ? 14 : radius;
  pane.clipsToBounds = YES;
  return pane;
}

inline UIButtonConfiguration* GlassButtonConfiguration(bool prominent) {
  if (@available(iOS 26.0, *)) {
    return prominent ? [UIButtonConfiguration prominentGlassButtonConfiguration]
                     : [UIButtonConfiguration glassButtonConfiguration];
  }
  return prominent ? [UIButtonConfiguration filledButtonConfiguration]
                   : [UIButtonConfiguration grayButtonConfiguration];
}

// A capsule with a title, in the launcher's red when it is the main one.
inline UIButton* GlassCapsule(NSString* title, bool prominent, id target, SEL action) {
  UIButtonConfiguration* configuration = GlassButtonConfiguration(prominent);
  if (prominent) {
    configuration.baseBackgroundColor = [UIColor colorWithRed:0.71 green:0.07 blue:0.16 alpha:1];
  }
  configuration.baseForegroundColor = UIColor.whiteColor;
  configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
  configuration.title = title;
  UIButton* button = [UIButton buttonWithConfiguration:configuration primaryAction:nil];
  [button addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
  return button;
}
