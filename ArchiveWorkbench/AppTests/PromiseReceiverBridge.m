#import "PromiseReceiverBridge.h"
NSString *MUReceiverContextFailure(NSFilePromiseReceiver *receiver, NSURL *destination) {
    @try {
        [receiver receivePromisedFilesAtDestination:destination options:@{} operationQueue:[NSOperationQueue new] reader:^(NSURL *url, NSError *error) {}];
        return @"";
    } @catch (NSException *exception) {
        return [NSString stringWithFormat:@"%@: %@", exception.name, exception.reason];
    }
}
