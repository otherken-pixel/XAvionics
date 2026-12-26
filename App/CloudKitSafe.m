#import "CloudKitSafe.h"

CKContainer * _Nullable XAVDefaultCloudKitContainer(void) {
    @try {
        return [CKContainer defaultContainer];
    } @catch (NSException *exception) {
        return nil;
    }
}
