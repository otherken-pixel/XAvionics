#import <CloudKit/CloudKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Returns the default CloudKit container, or nil if CloudKit throws (missing entitlement / unsigned build).
CKContainer * _Nullable XAVDefaultCloudKitContainer(void);

NS_ASSUME_NONNULL_END
