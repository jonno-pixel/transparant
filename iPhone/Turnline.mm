#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "LocalLibrary.h"
#include "Conversation.hpp"

using turnline::Conversation;
using turnline::Turn;

static UIColor *Plum(void) {
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark ?
            [UIColor colorWithRed:0.80 green:0.70 blue:1.00 alpha:1] :
            [UIColor colorWithRed:0.30 green:0.21 blue:0.50 alpha:1];
    }];
}

static NSString *DisplayBody(NSData *bytes, BOOL partial) {
    NSString *complete = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
    if (complete) { return complete; }
    if (partial) {
        for (NSUInteger trailing = 1; trailing <= 3 && trailing <= bytes.length; ++trailing) {
            NSData *prefix = [bytes subdataWithRange:NSMakeRange(0, bytes.length - trailing)];
            NSString *text = [[NSString alloc] initWithData:prefix encoding:NSUTF8StringEncoding];
            if (text) { return text; }
        }
        return @"";
    }
    return [@"Raw output bytes (Base64)\n" stringByAppendingString:[bytes base64EncodedStringWithOptions:0]];
}

@interface TurnCell : UITableViewCell
- (void)show:(NSString *)message fromUser:(BOOL)fromUser;
@end

@implementation TurnCell {
    UILabel *_body;
    UILabel *_speaker;
    UIView *_bubble;
    NSLayoutConstraint *_alignLeft;
    NSLayoutConstraint *_alignRight;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)identifier {
    if ((self = [super initWithStyle:style reuseIdentifier:identifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = UIColor.clearColor;
        _speaker = [[UILabel alloc] init];
        _speaker.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        _speaker.adjustsFontForContentSizeCategory = YES;
        _speaker.textColor = UIColor.secondaryLabelColor;
        _speaker.accessibilityElementsHidden = YES;
        _body = [[UILabel alloc] init];
        _body.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        _body.adjustsFontForContentSizeCategory = YES;
        _body.numberOfLines = 0;
        _body.textColor = UIColor.labelColor;
        UIStackView *words = [[UIStackView alloc] initWithArrangedSubviews:@[_speaker, _body]];
        words.axis = UILayoutConstraintAxisVertical;
        words.spacing = 4;
        words.translatesAutoresizingMaskIntoConstraints = NO;
        _bubble = [[UIView alloc] init];
        _bubble.layer.cornerRadius = 19;
        _bubble.layer.cornerCurve = kCACornerCurveContinuous;
        _bubble.translatesAutoresizingMaskIntoConstraints = NO;
        [_bubble addSubview:words];
        [self.contentView addSubview:_bubble];
        _alignLeft = [_bubble.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:8];
        _alignRight = [_bubble.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-8];
        [NSLayoutConstraint activateConstraints:@[
            [_bubble.widthAnchor constraintLessThanOrEqualToAnchor:self.contentView.widthAnchor multiplier:0.88],
            [_bubble.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:5],
            [_bubble.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-5],
            [words.leadingAnchor constraintEqualToAnchor:_bubble.leadingAnchor constant:13],
            [words.trailingAnchor constraintEqualToAnchor:_bubble.trailingAnchor constant:-13],
            [words.topAnchor constraintEqualToAnchor:_bubble.topAnchor constant:11],
            [words.bottomAnchor constraintEqualToAnchor:_bubble.bottomAnchor constant:-11]
        ]];
        _alignLeft.active = YES;
    }
    return self;
}

- (void)show:(NSString *)message fromUser:(BOOL)fromUser {
    _alignLeft.active = NO;
    _alignRight.active = NO;
    (fromUser ? _alignRight : _alignLeft).active = YES;
    _speaker.text = fromUser ? @"You" : @"Model";
    _body.text = message;
    _body.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", _speaker.text, message];
    _bubble.backgroundColor = fromUser ? [Plum() colorWithAlphaComponent:0.16] : UIColor.secondarySystemBackgroundColor;
}

@end

@interface ChatPage : UIViewController <UITableViewDataSource, UITableViewDelegate, UITextViewDelegate, UIDocumentPickerDelegate>
@end

@implementation ChatPage {
    LocalLibrary *_library;
    NSDictionary *_model;
    NSMutableArray<NSDictionary *> *_messages;
    std::unique_ptr<Conversation> _engine;
    dispatch_queue_t _work;
    std::atomic<bool> _stop;
    BOOL _busy;
    BOOL _hasModel;
    BOOL _replying;
    NSData *_partial;

    UILabel *_modelName;
    UITableView *_table;
    UIStackView *_empty;
    UILabel *_emptyTitle;
    UILabel *_emptyHint;
    UIButton *_importButton;
    UITextView *_composer;
    UILabel *_placeholder;
    UIButton *_send;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Turnline";
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.view.tintColor = Plum();
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    _work = dispatch_queue_create("Turnline.local-inference", DISPATCH_QUEUE_SERIAL);
    _stop.store(false);

    NSURL *base = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *root = [base URLByAppendingPathComponent:@"Turnline" isDirectory:YES];
    NSError *error = nil;
    if ([NSFileManager.defaultManager createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:&error]) {
        _library = [[LocalLibrary alloc] initWithDirectory:root];
    }
    _model = [_library modelRecord];
    _messages = [[_library readMessages] mutableCopy] ?: [NSMutableArray array];
    [self layoutPage];
    [self refreshControls];
    [self render:YES];
    if (_model) { [self prepareModel:_model removeIfRejected:NO]; }
    if (error) { dispatch_async(dispatch_get_main_queue(), ^{ [self presentIssue:error.localizedDescription]; }); }
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(suspendReply:)
                                               name:UIApplicationDidEnterBackgroundNotification object:nil];
}

- (void)layoutPage {
    _modelName = [[UILabel alloc] init];
    _modelName.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    _modelName.adjustsFontForContentSizeCategory = YES;
    _modelName.textColor = UIColor.secondaryLabelColor;
    _modelName.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [self.view addSubview:_modelName];
    _modelName.translatesAutoresizingMaskIntoConstraints = NO;

    _table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _table.dataSource = self;
    _table.delegate = self;
    _table.backgroundColor = UIColor.clearColor;
    _table.separatorStyle = UITableViewCellSeparatorStyleNone;
    _table.rowHeight = UITableViewAutomaticDimension;
    _table.estimatedRowHeight = 75;
    _table.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [_table registerClass:TurnCell.class forCellReuseIdentifier:@"Turn"];
    _table.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_table];

    UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage imageNamed:@"TurnlineMark"]];
    mark.contentMode = UIViewContentModeScaleAspectFit;
    [mark.heightAnchor constraintEqualToConstant:62].active = YES;
    [mark.widthAnchor constraintEqualToConstant:62].active = YES;
    _emptyTitle = [[UILabel alloc] init];
    _emptyTitle.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
    _emptyTitle.adjustsFontForContentSizeCategory = YES;
    _emptyTitle.numberOfLines = 0;
    _emptyTitle.textAlignment = NSTextAlignmentCenter;
    _emptyHint = [[UILabel alloc] init];
    _emptyHint.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _emptyHint.adjustsFontForContentSizeCategory = YES;
    _emptyHint.textColor = UIColor.secondaryLabelColor;
    _emptyHint.numberOfLines = 0;
    _emptyHint.textAlignment = NSTextAlignmentCenter;
    UIButtonConfiguration *importConfig = UIButtonConfiguration.filledButtonConfiguration;
    importConfig.title = @"Import GGUF";
    importConfig.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    importConfig.baseBackgroundColor = Plum();
    _importButton = [UIButton buttonWithConfiguration:importConfig primaryAction:nil];
    [_importButton addTarget:self action:@selector(pickModel) forControlEvents:UIControlEventTouchUpInside];
    _empty = [[UIStackView alloc] initWithArrangedSubviews:@[mark, _emptyTitle, _emptyHint, _importButton]];
    _empty.axis = UILayoutConstraintAxisVertical;
    _empty.alignment = UIStackViewAlignmentCenter;
    _empty.spacing = 11;
    _empty.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_empty];

    _composer = [[UITextView alloc] init];
    _composer.delegate = self;
    _composer.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    _composer.adjustsFontForContentSizeCategory = YES;
    _composer.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    _composer.layer.cornerRadius = 16;
    _composer.layer.cornerCurve = kCACornerCurveContinuous;
    _composer.textContainerInset = UIEdgeInsetsMake(10, 10, 10, 10);
    _composer.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _composer.autocorrectionType = UITextAutocorrectionTypeNo;
    _composer.spellCheckingType = UITextSpellCheckingTypeNo;
    _composer.smartQuotesType = UITextSmartQuotesTypeNo;
    _composer.smartDashesType = UITextSmartDashesTypeNo;
    _composer.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
    _composer.accessibilityLabel = @"Message";
    [_composer.heightAnchor constraintEqualToConstant:62].active = YES;
    _placeholder = [[UILabel alloc] init];
    _placeholder.text = @"Message";
    _placeholder.font = _composer.font;
    _placeholder.textColor = UIColor.placeholderTextColor;
    _placeholder.adjustsFontForContentSizeCategory = YES;
    _placeholder.isAccessibilityElement = NO;
    _placeholder.translatesAutoresizingMaskIntoConstraints = NO;
    [_composer addSubview:_placeholder];
    [NSLayoutConstraint activateConstraints:@[
        [_placeholder.leadingAnchor constraintEqualToAnchor:_composer.frameLayoutGuide.leadingAnchor constant:15],
        [_placeholder.topAnchor constraintEqualToAnchor:_composer.frameLayoutGuide.topAnchor constant:10]
    ]];
    _send = [UIButton buttonWithConfiguration:UIButtonConfiguration.filledButtonConfiguration primaryAction:nil];
    [_send setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [_send addTarget:self action:@selector(sendOrStop) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *entry = [[UIStackView alloc] initWithArrangedSubviews:@[_composer, _send]];
    entry.alignment = UIStackViewAlignmentCenter;
    entry.spacing = 10;
    entry.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:entry];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_modelName.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:18],
        [_modelName.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-18],
        [_modelName.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [_table.topAnchor constraintEqualToAnchor:_modelName.bottomAnchor constant:7],
        [_table.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:10],
        [_table.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-10],
        [_table.bottomAnchor constraintEqualToAnchor:entry.topAnchor constant:-8],
        [_empty.centerYAnchor constraintEqualToAnchor:_table.centerYAnchor],
        [_empty.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:36],
        [_empty.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-36],
        [entry.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:18],
        [entry.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-18],
        [entry.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor constant:-10]
    ]];
}

- (void)suspendReply:(NSNotification *)note { _stop.store(true); }
- (void)textViewDidChange:(UITextView *)view { [self refreshControls]; }

- (void)refreshControls {
    _modelName.text = _busy ? @"Preparing model…" : ([_model[@"files"] firstObject] ?: @"No model imported");
    _emptyTitle.text = _model ? @"Start the conversation" : @"Choose your model";
    _emptyHint.text = _model ? @"" : @"Import a compatible Qwen2 or Qwen2.5 Instruct GGUF from Files.";
    _emptyHint.hidden = _model != nil;
    _importButton.hidden = _model != nil;
    _importButton.enabled = _library && !_busy;
    _composer.editable = _hasModel && !_busy && !_replying;
    _placeholder.hidden = _composer.text.length > 0;
    UIButtonConfiguration *config = _send.configuration;
    config.title = _replying ? @"Stop" : @"Send";
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.baseBackgroundColor = Plum();
    _send.configuration = config;
    _send.enabled = !_busy && (_replying || (_hasModel && _composer.text.length > 0));

    __weak ChatPage *weakPage = self;
    const BOOL hasRecord = _model != nil;
    UIAction *model = [UIAction actionWithTitle:hasRecord ? @"Delete Model" : @"Import Model"
        image:[UIImage systemImageNamed:hasRecord ? @"trash" : @"folder"] identifier:nil handler:^(__kindof UIAction *action) {
        if (hasRecord) { [weakPage confirmDeletion:YES]; }
        else { [weakPage pickModel]; }
    }];
    if (hasRecord) { model.attributes = UIMenuElementAttributesDestructive; }
    UIAction *chat = [UIAction actionWithTitle:@"Delete Chat" image:[UIImage systemImageNamed:@"trash"]
        identifier:nil handler:^(__kindof UIAction *action) { [weakPage confirmDeletion:NO]; }];
    chat.attributes = UIMenuElementAttributesDestructive;
    UIBarButtonItem *options = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"]
        menu:[UIMenu menuWithChildren:@[model, chat]]];
    options.accessibilityLabel = @"Chat options";
    options.enabled = _library && !_busy && !_replying;
    self.navigationItem.rightBarButtonItem = options;
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return _messages.count + (_partial ? 1 : 0);
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    TurnCell *cell = [table dequeueReusableCellWithIdentifier:@"Turn" forIndexPath:indexPath];
    if ((NSUInteger)indexPath.row == _messages.count) { [cell show:DisplayBody(_partial, YES) fromUser:NO]; }
    else {
        NSDictionary *row = _messages[indexPath.row];
        [cell show:DisplayBody(row[@"body"], NO) fromUser:[row[@"user"] boolValue]];
    }
    return cell;
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)table contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point {
    if ((NSUInteger)indexPath.row >= _messages.count) { return nil; }
    NSString *words = [[NSString alloc] initWithData:_messages[indexPath.row][@"body"] encoding:NSUTF8StringEncoding];
    if (!words) { return nil; }
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
        return [UIMenu menuWithChildren:@[[UIAction actionWithTitle:@"Copy Message" image:[UIImage systemImageNamed:@"doc.on.doc"]
            identifier:nil handler:^(__kindof UIAction *action) { UIPasteboard.generalPasteboard.string = words; }]]];
    }];
}

- (void)render:(BOOL)scroll {
    const NSUInteger rows = _messages.count + (_partial ? 1 : 0);
    _empty.hidden = rows != 0;
    const BOOL atBottom = _table.contentSize.height <= _table.contentOffset.y + _table.bounds.size.height + 60;
    [_table reloadData];
    if (rows && (scroll || atBottom)) {
        [_table layoutIfNeeded];
        [_table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:rows - 1 inSection:0]
                        atScrollPosition:UITableViewScrollPositionBottom animated:NO];
    }
}

- (void)presentIssue:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Turnline" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)pickModel {
    if (!_library || _busy) { return; }
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData] asCopy:NO];
    picker.allowsMultipleSelection = YES;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)locations {
    _busy = YES;
    [self refreshControls];
    dispatch_async(_work, ^{
        NSError *error = nil;
        NSDictionary *record = [self->_library importModel:locations error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (record) { [self prepareModel:record removeIfRejected:YES]; }
            else {
                self->_busy = NO;
                [self refreshControls];
                [self presentIssue:error.localizedDescription ?: @"The model could not be imported."];
            }
        });
    });
}

- (void)prepareModel:(NSDictionary *)record removeIfRejected:(BOOL)clean {
    _busy = YES;
    _model = record;
    [self refreshControls];
    dispatch_async(_work, ^{
        NSString *failure = nil;
        BOOL removed = NO;
        try {
            std::vector<std::string> paths;
            for (NSURL *url in [self->_library locationsForModel:record]) { paths.emplace_back(url.fileSystemRepresentation); }
            self->_engine = std::make_unique<Conversation>(paths);
        } catch (const std::exception &error) {
            failure = [NSString stringWithUTF8String:error.what()] ?: @"Model load failed.";
            if (clean) {
                NSError *cleanupError = nil;
                removed = [self->_library removeModel:&cleanupError];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_busy = NO;
            self->_hasModel = failure == nil;
            if (removed) { self->_model = nil; }
            [self refreshControls];
            if (failure) { [self presentIssue:failure]; }
        });
    });
}

- (void)sendOrStop {
    if (_replying) { _stop.store(true); return; }
    NSData *sent = [_composer.text dataUsingEncoding:NSUTF8StringEncoding];
    if (!_hasModel || _busy || !sent.length) { return; }
    NSString *modelID = _model[@"id"];
    NSArray<NSDictionary *> *snapshot = [_messages copy];
    _stop.store(false);
    _replying = YES;
    [self refreshControls];

    dispatch_async(_work, ^{
        NSString *failure = nil;
        NSMutableData *draftReply = [NSMutableData data];
        NSMutableArray<NSNumber *> *generated = [NSMutableArray array];
        NSUInteger chunks = 0;
        BOOL ended = NO;
        try {
            std::vector<Turn> transcript;
            for (NSDictionary *row in snapshot) {
                if (![row[@"model"] isEqualToString:modelID]) { continue; }
                NSData *body = row[@"body"];
                Turn turn{[row[@"user"] boolValue] ? Turn::Speaker::person : Turn::Speaker::assistant,
                          std::string(body.length ? static_cast<const char *>(body.bytes) : "", body.length), {}};
                for (id token in row[@"tokens"]) {
                    if (![token isKindOfClass:NSNumber.class]) { throw std::runtime_error("A saved model token is unreadable."); }
                    turn.generated_ids.push_back([token intValue]);
                }
                transcript.push_back(std::move(turn));
            }
            const auto response = self->_engine->send(transcript,
                std::string_view(static_cast<const char *>(sent.bytes), sent.length), self->_stop, [&] {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [self->_messages addObject:@{@"user": @YES, @"body": sent, @"model": modelID, @"tokens": @[]}];
                        self->_composer.text = @"";
                        [self saveMessages];
                        [self render:YES];
                        [self refreshControls];
                    });
                }, [&](std::string_view bytes) {
                    @autoreleasepool {
                        [draftReply appendBytes:bytes.data() length:bytes.size()];
                        if (++chunks % 4 == 1) {
                            NSData *visible = [draftReply copy];
                            dispatch_async(dispatch_get_main_queue(), ^{
                                self->_partial = visible;
                                [self render:NO];
                            });
                        }
                    }
                });
            ended = response.finish == turnline::Finish::model_end;
            if (response.finish == turnline::Finish::limit) {
                failure = @"The model context is full. The generated reply has been kept in full.";
            }
            for (const auto token : response.turn.generated_ids) { [generated addObject:@(token)]; }
        } catch (const std::exception &error) {
            failure = [NSString stringWithUTF8String:error.what()] ?: @"The reply failed.";
        }
        NSData *bytes = [draftReply copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (bytes.length || ended || generated.count) {
                [self->_messages addObject:@{@"user": @NO, @"body": bytes, @"model": modelID, @"tokens": generated}];
                [self saveMessages];
            }
            self->_partial = nil;
            self->_replying = NO;
            [self render:NO];
            [self refreshControls];
            if (failure) { [self presentIssue:failure]; }
        });
    });
}

- (void)saveMessages {
    NSError *error = nil;
    if (![_library writeMessages:_messages error:&error]) {
        [self presentIssue:error.localizedDescription ?: @"Unable to save the conversation."];
    }
}

- (void)confirmDeletion:(BOOL)model {
    NSString *title = model ? @"Delete Model" : @"Delete Chat";
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDestructive handler:^(__kindof UIAlertAction *action) {
        if (!model) {
            NSError *error = nil;
            if ([self->_library writeMessages:@[] error:&error]) {
                [self->_messages removeAllObjects];
                self->_composer.text = @"";
                [self render:NO];
                [self refreshControls];
            } else { [self presentIssue:error.localizedDescription]; }
            return;
        }
        self->_busy = YES;
        [self refreshControls];
        dispatch_async(self->_work, ^{
            self->_engine.reset();
            NSError *error = nil;
            BOOL deleted = [self->_library removeModel:&error];
            dispatch_async(dispatch_get_main_queue(), ^{
                self->_busy = NO;
                self->_hasModel = NO;
                if (deleted) { self->_model = nil; }
                [self refreshControls];
                if (!deleted) { [self presentIssue:error.localizedDescription]; }
            });
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end

@interface TurnlineScene : UIResponder <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end

@implementation TurnlineScene
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options {
    if (![scene isKindOfClass:UIWindowScene.class]) { return; }
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:[[ChatPage alloc] init]];
    navigation.view.tintColor = Plum();
    self.window.rootViewController = navigation;
    [self.window makeKeyAndVisible];
}
@end

@interface TurnlineAppDelegate : UIResponder <UIApplicationDelegate>
@end
@implementation TurnlineAppDelegate
@end

int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(TurnlineAppDelegate.class)); }
}
