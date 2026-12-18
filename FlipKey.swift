import Cocoa
import Carbon
import ServiceManagement

let en = Array("`qwertyuiop[]asdfghjkl;'zxcvbnm,./~QWERTYUIOP{}ASDFGHJKL:\"ZXCVBNM<>?")
let ru = Array("ёйцукенгшщзхъфывапролджэячсмитьбю.ЁЙЦУКЕНГШЩЗХЪФЫВАПРОЛДЖЭЯЧСМИТЬБЮ,")
let forward=Dictionary(uniqueKeysWithValues:zip(en,ru))
let backward=Dictionary(uniqueKeysWithValues:zip(ru,en))
let smartKeys:[Character:Character]=["’":"'","‘":"'","“":"\"","”":"\""]
func letterKey(_ c:Character)->Bool {
 !c.isLetter && forward[smartKeys[c] ?? c]?.isLetter==true
}
func wordKey(_ c:Character)->Bool {
 c.isLetter || c.isNumber || c=="_" || letterKey(c)
}
func englishTarget(_ s:String)->Bool? {
 for c in s.reversed() where c.isLetter {
 if backward[c] != nil {return true}
 if forward[c] != nil {return false}
 }
 if let c=s.last(where:{!$0.isWhitespace}),letterKey(c) {return false}
 return nil
}
func flip(_ s:String)->String {
 var english=false
 if let first=s.first(where:{$0.isLetter}) {english=backward[first] != nil}
 return String(s.map{ raw in
 let c=smartKeys[raw] ?? raw
 if c.isLetter {
 if backward[c] != nil {english=true}
 else if forward[c] != nil {english=false}
 }
 if let a=forward[c],let b=backward[c] {return english ? b:a}
 return forward[c] ?? backward[c] ?? c
 })
}
func change(_ s:String,_ mode:Int)->String {
 if mode == 1 { return s.uppercased() }
 if mode == 2 { return s.lowercased() }
 return s.map{$0.isUppercase ? $0.lowercased():$0.uppercased()}.joined()
}
func last(_ s:String)->NSRange? {
 let tail=s.reversed().prefix(while:wordKey)
 guard !tail.isEmpty else{return nil}
 let length=tail.reduce(0){$0+$1.utf16.count}
 return NSRange(location:s.utf16.count-length,length:length)
}
struct Boundary {
 let end:Int
 let length:Int
 let fingerprint:Int
 init(_ word:String,_ end:Int){
 self.end=end
 length=word.utf16.count
 fingerprint=word.hashValue
 }
}
func suffixRange(_ selected:String,_ cursor:Int,_ prior:Boundary?)->NSRange? {
 guard var r=last(selected) else{return nil}
 if let b=prior {
 let split=selected.utf16.count-(cursor-b.end)
 if split>=b.length && split<=selected.utf16.count && split>r.location &&
 (selected as NSString).substring(with:NSRange(location:split-b.length,length:b.length)).hashValue==b.fingerprint {
 r = split==selected.utf16.count ? NSRange(location:split-b.length,length:b.length) : NSRange(location:split,length:selected.utf16.count-split)
 }
 }
 return r.length==0 ? nil:r
}
func withoutSpaces(_ s:String)->String {
 var end=s.endIndex
 while end>s.startIndex {
 let i=s.index(before:end)
 guard s[i]==" " || s[i]=="\u{00a0}" else{break}
 end=i
 }
 return String(s[..<end])
}
func correctionRange(_ s:String,_ cursor:Int,_ prior:Boundary?)->NSRange? {
 let core=withoutSpaces(s)
 let spaces=s.utf16.count-core.utf16.count
 guard let r=suffixRange(core,cursor-spaces,prior) else{return nil}
 return NSRange(location:r.location,length:r.length+spaces)
}
// Option-Shift-Left can stop at a punctuation key inside a mistyped Russian word.
// Extend only when the editor value agrees with the actual selection.
func keyPrefix(_ value:String?,_ cursor:Int,_ selected:String)->String? {
 guard let value,cursor>=selected.utf16.count,cursor<=value.utf16.count else{return nil}
 let start=cursor-selected.utf16.count
 let field=value as NSString
 guard field.substring(with:NSRange(location:start,length:selected.utf16.count))==selected else{return nil}
 let left=field.substring(to:start)
 guard left.last.map(letterKey)==true || selected.first.map(letterKey)==true else{return nil}
 let extra=left.reversed().prefix(257).prefix(while:wordKey)
 guard !extra.isEmpty,extra.count<=256 else{return nil}
 return String(extra.reversed())
}
enum ReplacementOutcome {
 case cancelled, unconfirmed, confirmed
}

// The editor may apply a write even if its reply times out. Never retry it.
func replaceOnce(value: String, target: CFRange, original: String, result: String,
                 stillSelected: () -> Bool, write: (String) -> Bool,
                 readBack: () -> String?) -> ReplacementOutcome {
 guard target.location >= 0, target.length > 0,
       target.length == original.utf16.count,
       target.location <= value.utf16.count - target.length,
       let span = Range(NSRange(location: target.location, length: target.length), in: value),
       value[span].utf16.elementsEqual(original.utf16) else { return .cancelled }

 let expected = value.replacingCharacters(in: span, with: result)
 guard stillSelected() else { return .cancelled }
 guard write(result), let after = readBack(),
       after.utf16.elementsEqual(expected.utf16) else { return .unconfirmed }
 return .confirmed
}

func testReplacement() {
 let field = "🙂 Ghbdtn!"
 func check(_ outcome: ReplacementOutcome, target: CFRange = CFRange(location: 3, length: 6),
            current: Bool = true, accepted: Bool = true, after: String? = "🙂 Привет!") {
  var writes = [String]()
  let actual = replaceOnce(value: field, target: target, original: "Ghbdtn", result: "Привет",
                           stillSelected: { current },
                           write: { writes.append($0); return accepted },
                           readBack: { after })
  precondition(actual == outcome)
  precondition(writes == (outcome == .cancelled ? [] : ["Привет"]))
 }
 check(.confirmed)
 check(.cancelled, current: false)
 check(.cancelled, target: CFRange(location: 2, length: 6))
 check(.cancelled, target: CFRange(location: Int.max, length: 6))
 check(.unconfirmed, accepted: false)
 check(.unconfirmed, after: nil)
 check(.unconfirmed, after: field)
 check(.unconfirmed, after: "🙂 Привет?")
 precondition(replaceOnce(value: "aßb", target: CFRange(location: 1, length: 1),
                         original: "ß", result: "SS", stillSelected: { true },
                         write: { $0 == "SS" }, readBack: { "aSSb" }) == .confirmed)
}

if CommandLine.arguments.contains("--test"){
 testReplacement()
 precondition(flip("Ghbdtn") == "Привет" && flip("руддщ") == "hello")
 precondition(flip("Привет, мир.") == "Ghbdtn? vbh/")
 precondition(last("🙂 abc  ") == nil && last("abc\n")==nil && last("abc\t")==nil)
 for prefix in ["","🙂 ","строка\n","строка\nещё\n"] {
 let a="йцуйуц", b=flip(a), end=prefix.utf16.count+a.utf16.count
 precondition(b=="qweqew" && suffixRange(a,end,nil)==NSRange(location:0,length:6))
 let marker=Boundary(b,end)
 precondition(suffixRange(b,end,marker)==NSRange(location:0,length:6))
 for tail in [" ","   ","\u{00a0}"] {
 let n=tail.utf16.count
 precondition(correctionRange(b+tail,end+n,marker)==NSRange(location:0,length:6+n))
 precondition(correctionRange(b+"й"+tail,end+1+n,marker)==NSRange(location:6,length:1+n))
 precondition(correctionRange("й"+tail,1+n,nil)==NSRange(location:0,length:1+n))
 precondition(flip("Ghbdtn"+tail)=="Привет"+tail)
 precondition(correctionRange("abc\n"+tail,4+n,nil)==nil)
 precondition(correctionRange(tail,n,nil)==nil)
 }
 precondition(suffixRange(b+"йц",end+2,marker)==NSRange(location:6,length:2))
 precondition(suffixRange(b+"й",end+1,marker)==NSRange(location:6,length:1))
 precondition(suffixRange("другое",end,marker)==NSRange(location:0,length:6))
 }
 precondition(change("Яa",0) == "яA")
 precondition(flip("qweqw")=="йцуйц" && flip("Привет мир")=="Ghbdtn vbh")
 precondition(flip("Ghbdtn vbh")=="Привет мир")
 for sample in ["йцуйцу","йцуйцуqweqweйцуйцйу","йцqw","ЯaБb"] {
 precondition(flip(flip(sample))==sample)
 }
 precondition(flip("йцуйцуqweqweйцуйцйу")=="qweqweйцуйцуqweqwqe")
 precondition(englishTarget("йцqw")==false && englishTarget("qwйц")==true)
 precondition(suffixRange("qweqweйц",8,Boundary("йц",8))==NSRange(location:6,length:2))
 for (input,output) in [(",","б"),("<","Б"),("hf,jnf","работа"),(",fyfy","банан"),("rhf, ","краб "),("hf,,b","рабби")] {
 precondition(flip(input)==output && flip(output)==input)
 }
 precondition(englishTarget(", ")==false && englishTarget("б")==true)
 precondition(keyPrefix("hf,jnf",6,"jnf")=="hf,")
 precondition(keyPrefix("🙂 hf,jnf ",10,"jnf ")=="hf,")
 precondition(keyPrefix("rhf,",4,",")=="rhf")
 precondition(keyPrefix("a, test",7,"test")==nil)
 precondition(keyPrefix("hf,jnf",6,"abc")==nil)
 for (key,letter) in zip(en,ru) where !key.isLetter && letter.isLetter {
 let a=String(key),b=String(letter)
 precondition(flip(a)==b && flip(b)==a && englishTarget(a)==false)
 for input in [a+"nj","rh"+a+"v","nf"+a] {
 precondition(last(input)==NSRange(location:0,length:input.utf16.count))
 precondition(flip(flip(input))==input)
 }
 precondition(keyPrefix("rh"+a+"v",4,"v")=="rh"+a)
 precondition(keyPrefix("rh"+a,3,a)=="rh")
 }
 precondition(flip("'nj")=="это" && flip("’nj")=="это" && flip("“nj")=="Это")
 precondition(flip("gj'v")=="поэм" && flip("эЭ")=="'\"")
 print("OK");exit(0)
}
let prefs = UserDefaults.standard
prefs.register(defaults:["layout":"⌃Esc","source":"⇧⌘","case":"⌃⇧Esc","word":true,"sound":true])
let actions = ["layout","source","case"]
let names = ["layout":"Исправить текст","source":"Язык ввода","case":"Регистр"]
func sourceID(_ src:TISInputSource)->String {
 guard let p=TISGetInputSourceProperty(src,kTISPropertyInputSourceID) else{return ""}
 return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
}
func sources()->[TISInputSource] {
 (TISCreateInputSourceList(nil,false).takeRetainedValue() as NSArray as? [TISInputSource]) ?? []
}
if CommandLine.arguments.contains("--sources"){
 print(sources().map(sourceID).filter{$0.contains("keylayout")});exit(0)
}
func readAX(_ e:AXUIElement,_ k:String)->CFTypeRef?{
 var v:CFTypeRef?
 AXUIElementCopyAttributeValue(e,k as CFString,&v)
 return v
}
func selectRange(_ e:AXUIElement,_ r:CFRange)->Bool{
 var x=r
 return AXUIElementSetAttributeValue(e,"AXSelectedTextRange" as CFString,AXValueCreate(.cfRange,&x)!) == .success
}
let mask:CGEventFlags = [.maskCommand,.maskShift,.maskControl,.maskAlternate]
func chord(_ flags:CGEventFlags)->String{
 (flags.contains(.maskControl) ? "⌃":"") + (flags.contains(.maskAlternate) ? "⌥":"") + (flags.contains(.maskShift) ? "⇧":"") + (flags.contains(.maskCommand) ? "⌘":"")
}
let keys:[Int:String] = [53:"Esc",49:"Space",36:"Return",48:"Tab",0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",31:"O",32:"U",34:"I",35:"P",37:"L",38:"J",40:"K",45:"N",46:"M"]
class Controller:NSObject,NSApplicationDelegate {
 var item:NSStatusItem!
 var hot:EventHotKeyRef?
 func registerEscape(){
 if let hot {UnregisterEventHotKey(hot);self.hot=nil}
 guard !paused,recording.isEmpty,tap != nil,prefs.string(forKey:"layout")=="⌃Esc" else{return}
 RegisterEventHotKey(UInt32(kVK_Escape),UInt32(controlKey),EventHotKeyID(signature:0x464C4950,id:1),GetApplicationEventTarget(),0,&hot)
 }
 var tap:CFMachPort?
 var queued:AXUIElement?
 var busy=false {
 didSet {
 if !busy,let field=queued {
 queued=nil
 DispatchQueue.main.async {
 guard !self.busy,!self.paused,let e=self.focused(),CFEqual(e,field) else{return}
 self.busy=true
 self.waitRelease("layout",NSWorkspace.shared.frontmostApplication?.processIdentifier,0)
 }
 }
 }
 }
 var paused=false, blocked=false
 var pending="", recording="", status="Готово"
 var swallowed=Set<Int>()
 var window:NSWindow?
 var buttons=[String:NSButton]()
 func applicationDidFinishLaunching(_ n:Notification){
 item=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
 item.button?.title="Я/A"
 var spec=EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
 InstallEventHandler(GetApplicationEventTarget(),{_,_,_ in
 if !control.busy && !control.paused && control.recording.isEmpty {
 control.busy=true
 control.waitRelease("layout",NSWorkspace.shared.frontmostApplication?.processIdentifier,0)
 }
 return noErr
 },1,&spec,nil,nil)
 connect()
 Timer.scheduledTimer(withTimeInterval:3,repeats:true){_ in self.connect()}
 if !AXIsProcessTrusted(){settings();_ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)}
 }
 func connect(){
 if let tap, CGEvent.tapIsEnabled(tap:tap) {return}
 if tap == nil && AXIsProcessTrusted(){
 tap=CGEvent.tapCreate(tap:.cghidEventTap,place:.headInsertEventTap,options:.defaultTap,eventsOfInterest: (1<<10)|(1<<11)|(1<<12)|(1<<1)|(1<<3),callback:{_,t,e,_ in
 return control.event(t,e) ? nil:Unmanaged.passUnretained(e)
 },userInfo:nil)
 registerEscape()
 if let tap { CFRunLoopAddSource(CFRunLoopGetMain(),CFMachPortCreateRunLoopSource(nil,tap,0),.commonModes) }
 }
 if let tap, !CGEvent.tapIsEnabled(tap:tap){CGEvent.tapEnable(tap:tap,enable:true)}
 menu()
 }
 func menu(){
 let m=NSMenu()
 func add(_ s:String,_ a:Selector?=nil){
 let i=m.addItem(withTitle:s,action:a,keyEquivalent:"");i.target=self
 }
 add("FlipKey  ·  " + (tap == nil ? "Нужен доступ":paused ? "Пауза":status))
 if tap == nil {add("Разрешить доступ…",#selector(access))}
 for k in actions { add(names[k]! + "   " + prefs.string(forKey:k)!) }
 m.addItem(.separator())
 add(paused ? "Продолжить":"Приостановить",#selector(toggle))
 add("Настройки…",#selector(settings))
 add("Завершить FlipKey",#selector(quit))
 item.menu=m
 item.button?.title = paused ? "Ⅱ":tap == nil ? "Я/A!":"Я/A"
 }
 @objc func quit(){NSApp.terminate(nil)}
 @objc func toggle(){paused.toggle();registerEscape();menu()}
 @objc func access(){NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)}
 func event(_ t:CGEventType,_ e:CGEvent)->Bool{
 if t == .tapDisabledByTimeout || t == .tapDisabledByUserInput {pending=""; if let tap{CGEvent.tapEnable(tap:tap,enable:true)};return false}
 let code=Int(e.getIntegerValueField(.keyboardEventKeycode))
 if t == .keyUp {return swallowed.remove(code) != nil}
 let f=chord(e.flags.intersection(mask))
 var s=""
 if t == .flagsChanged {
 if f.isEmpty { if !blocked {s=pending};blocked=false;pending="" }
 else if f.count>pending.count {pending=f}
 } else {
 blocked = !f.isEmpty
 guard t == .keyDown else{return false}
 if swallowed.contains(code){return true}
 if !recording.isEmpty && code==53 && f.isEmpty {cancel();return true}
 guard !f.isEmpty,let key=keys[code] else{return false}
 s=f+key
 }
 guard !s.isEmpty else{return false}
 if !recording.isEmpty {
 guard s.count>=2 else{return false}
 if !actions.contains(where:{$0 != recording && prefs.string(forKey:$0)==s}) {prefs.set(s,forKey:recording)}
 else {NSSound.beep()}
 cancel();menu()
 } else {
 guard !paused,let k=actions.first(where:{prefs.string(forKey:$0)==s}) else{return false}
 if k=="source" {
 DispatchQueue.main.async {self.switchSource()}
 } else {
 let pid=NSWorkspace.shared.frontmostApplication?.processIdentifier
 if !busy {
 busy=true
 self.waitRelease(k,pid,0)
 } else if k=="layout" {queued=focused()}
 }
 }
 if t == .keyDown {swallowed.insert(code);return true}
 return false
 }
 func switchSource(_ requested:Bool?=nil){
 let current=sourceID(TISCopyCurrentKeyboardInputSource().takeRetainedValue())
 let toEnglish=requested ?? current.contains("Russian")
 let id=toEnglish ? "com.apple.keylayout.ABC":"com.apple.keylayout.RussianWin"
 guard let src=sources().first(where:{sourceID($0)==id}),TISSelectInputSource(src)==noErr else{return fail("Язык недоступен")}
 status=toEnglish ? "ABC":"Русская — ПК";menu()
 }
 func fail(_ msg:String){status=msg;if prefs.bool(forKey:"sound"){NSSound.beep()};menu()}
 func waitRelease(_ k:String,_ pid:pid_t?,_ n:Int){
 DispatchQueue.main.asyncAfter(deadline:.now()+0.025){
 guard NSWorkspace.shared.frontmostApplication?.processIdentifier==pid, !self.paused else{self.busy=false;return}
 if !CGEventSource.flagsState(.combinedSessionState).intersection(mask).isEmpty {
 if n<80 {self.waitRelease(k,pid,n+1)} else {self.busy=false;self.fail("Отпустите клавиши")}
 return
 }
 self.busy=false
 self.edit(k)
 }
 }
 func range(_ e:AXUIElement)->CFRange? {
 var r=CFRange()
 guard let v=readAX(e,"AXSelectedTextRange"),CFGetTypeID(v)==AXValueGetTypeID(),AXValueGetValue(v as! AXValue,.cfRange,&r),r.location>=0 else{return nil}
 return r
 }
 func focused()->AXUIElement? {
 guard let obj=readAX(AXUIElementCreateSystemWide(),"AXFocusedUIElement"), CFGetTypeID(obj)==AXUIElementGetTypeID() else{return nil}
 return (obj as! AXUIElement)
 }
 var marker:(AXUIElement,Boundary)?
 enum Arrow: CGKeyCode { case left = 123, right = 124 }
 func arrow(_ e:AXUIElement,_ code:Arrow,_ flags:CGEventFlags){
 var pid:pid_t=0
 guard AXUIElementGetPid(e,&pid) == .success else{return}
 for down in [true,false] {
 guard let event=CGEvent(keyboardEventSource:nil,virtualKey:code.rawValue,keyDown:down) else{return}
 event.flags=flags
 event.postToPid(pid)
 }
 }
 func edit(_ k:String){
 guard let e=focused(),readAX(e,"AXSubrole") as? String != "AXSecureTextField",let old=range(e) else{return fail("Поле не поддерживается")}
 AXUIElementSetMessagingTimeout(e,0.3)
 if old.length == 0 && (!prefs.bool(forKey:"word") || old.location == 0) { return }
 // Refuse unsupported editors before synthesizing a selection.
 var writable = DarwinBoolean(false)
 guard AXUIElementIsAttributeSettable(e, kAXSelectedTextAttribute as CFString, &writable) == .success,
       writable.boolValue else { return fail("Редактор не разрешает замену через Accessibility") }
 guard let value = readAX(e,"AXValue") as? String else { return fail("Нельзя проверить текст поля") }
 if old.length>0 {
 marker=nil
 return replace(k,e,old,old,value,nil)
 }
 if old.location<=value.utf16.count,
 (value as NSString).substring(to:old.location).last?.isWhitespace==true,
 (k != "layout" || withoutSpaces(value)==value),
 old.location==value.utf16.count {
 marker=nil;status="Нет слова";menu();return
 }
 expand(k,e,old,value,false)
 }
 func expand(_ k:String,_ e:AXUIElement,_ old:CFRange,_ value:String,_ retry:Bool){
 busy=true
 arrow(e,.left,[.maskShift,.maskAlternate])
 DispatchQueue.main.asyncAfter(deadline:.now()+0.095){
 self.busy=false
 guard !self.paused,let focus=self.focused(),CFEqual(e,focus),let r=self.range(e),r.length>0,r.location+r.length==old.location else{return self.fail("Слово не выделено")}
 guard let selected=readAX(e,"AXSelectedText") as? String,selected.utf16.count==r.length else{self.arrow(e,.right,[]);return self.fail("Текст недоступен")}
 let prior=self.marker.flatMap{CFEqual($0.0,e) && k=="layout" ? $0.1:nil}
 if k=="layout",!retry,r.location>0,withoutSpaces(selected).isEmpty {
 return self.expand(k,e,old,value,true)
 }
 if k=="layout",let extra=keyPrefix(value,old.location,selected) {
 let full=extra+selected
 if let match=correctionRange(full,old.location,prior), match.length>r.length {
 let wanted=(full as NSString).substring(with:match)
 let count=wanted.count-selected.count
 guard count>0 else{self.arrow(e,.right,[]);return}
 self.busy=true
 for _ in 0..<count {self.arrow(e,.left,.maskShift)}
 DispatchQueue.main.asyncAfter(deadline:.now()+0.09){
 self.busy=false
 self.replace(k,e,old,CFRange(location:old.location-match.length,length:match.length),value,wanted)
 }
 return
 }
 }
 guard let suffix=(k=="layout" ? correctionRange(selected,old.location,prior):suffixRange(selected,old.location,prior)) else{
 self.arrow(e,.right,[]);self.status="Нет новых символов";self.menu();return
 }
 let expected=(selected as NSString).substring(with:suffix)
 let skip=selected.dropLast(expected.count).count
 guard skip<=256 else{self.arrow(e,.right,[]);return self.fail("Слишком длинное слово")}
 if skip==0 {return self.replace(k,e,old,r,value,expected)}
 self.busy=true
 for _ in 0..<skip {self.arrow(e,.right,.maskShift)}
 DispatchQueue.main.asyncAfter(deadline:.now()+0.08){
 self.busy=false
 self.replace(k,e,old,CFRange(location:old.location-suffix.length,length:suffix.length),value,expected)
 }
 }
 }
 func replace(_ k:String,_ e:AXUIElement,_ old:CFRange,_ target:CFRange,_ value:String,_ wanted:String?){
 guard !paused,let current=focused(),CFEqual(e,current),let actual=range(e),actual.location==target.location,actual.length==target.length else{return fail("Выделение изменилось")}
 func restore(){if old.length==0 {self.arrow(e,.right,[])}}
 guard let s=readAX(e,"AXSelectedText") as? String,s.utf16.count==target.length,wanted==nil || wanted==s else{restore();return fail("Текст недоступен")}
 let result=k=="layout" ? flip(s):change(s,prefs.integer(forKey:"mode"))
 guard result != s else{restore();return self.fail("Нет изменений")}
 func sameField() -> Bool {
  guard !paused, let current = focused() else { return false }
  return CFEqual(current, e)
 }
 let outcome = replaceOnce(value: value, target: target, original: s, result: result,
  stillSelected: {
   guard sameField(), let text = readAX(e, "AXValue") as? String,
         text.utf16.elementsEqual(value.utf16),
         let selected = readAX(e, "AXSelectedText") as? String,
         selected.utf16.elementsEqual(s.utf16),
         let now = self.range(e) else { return false }
   return now.location == target.location && now.length == target.length && sameField()
  },
  write: { replacement in
   AXUIElementSetAttributeValue(e, kAXSelectedTextAttribute as CFString, replacement as CFString) == .success
  },
  readBack: { sameField() ? readAX(e, "AXValue") as? String : nil })
 marker = nil
 switch outcome {
 case .cancelled:
  return fail("Выделение или текст изменились")
 case .unconfirmed:
  return fail("Проверьте текст — замена не подтверждена")
 case .confirmed:
  break
 }
 let end = target.location + result.utf16.count
 if sameField(), let pos = range(e) {
  let caretAtEnd = pos.location == end && pos.length == 0
  let resultSelected = pos.location == target.location && pos.length == result.utf16.count
  if old.length > 0 && caretAtEnd {
   _ = selectRange(e, CFRange(location: target.location, length: result.utf16.count))
  } else if old.length == 0 && k == "layout" {
   if caretAtEnd || (resultSelected && selectRange(e, CFRange(location: end, length: 0))) {
    let core = withoutSpaces(result)
    marker = (e, Boundary(core, target.location + core.utf16.count))
   }
  }
 }
 if k == "layout", let english = englishTarget(s), sameField() {
  switchSource(english)
 } else {
  status = k == "layout" ? "Текст исправлен" : "Регистр изменён"
  menu()
 }
 }
 func cancel(){recording="";registerEscape();for (k,b) in buttons {b.title=prefs.string(forKey:k)!}}
 @objc func record(_ b:NSButton){cancel();recording=b.identifier!.rawValue;registerEscape();b.title="Нажмите клавиши…"}
 @objc func check(_ b:NSButton){
 let key=b.identifier!.rawValue
 if key=="login" {
 do{if b.state == .on {try SMAppService.mainApp.register()}else{try SMAppService.mainApp.unregister()}}
 catch {b.state = .off;NSAlert(error:error).runModal()}
 } else {prefs.set(b.state == .on,forKey:key)}
 }
 @objc func mode(_ p:NSPopUpButton){prefs.set(p.indexOfSelectedItem,forKey:"mode")}
 @objc func settings(){
 if window == nil {
 let w=NSWindow(contentRect:NSMakeRect(0,0,460,430),styleMask:[.titled,.closable],backing:.buffered,defer:false)
 w.title="FlipKey — Настройки";w.isReleasedWhenClosed=false;w.center();window=w
 func put(_ v:NSView,_ x:Int,_ y:Int,_ width:Int){v.frame=NSMakeRect(CGFloat(x),CGFloat(y),CGFloat(width),30);w.contentView!.addSubview(v)}
 func label(_ s:String,_ y:Int){put(NSTextField(labelWithString:s),22,y,415)}
 label("Нажмите кнопку и задайте сочетание. Esc отменяет запись.",382)
 for (i,k) in actions.enumerated(){
 let y=347-i*40
 label(names[k]!,y-6)
 let b=NSButton(title:prefs.string(forKey:k)!,target:self,action:#selector(record))
 b.identifier=NSUserInterfaceItemIdentifier(k);buttons[k]=b;put(b,235,y,200)
 }
 label("Режим регистра",221)
 let p=NSPopUpButton();p.addItems(withTitles:["Инвертировать","ВСЕ ПРОПИСНЫЕ","все строчные"]);p.selectItem(at:prefs.integer(forKey:"mode"));p.target=self;p.action=#selector(mode);put(p,235,227,200)
 for (i,row) in [("word","Без выделения менять последнее слово"),("sound","Звуковой сигнал при ошибке"),("login","Запускать при входе в macOS")].enumerated(){
 let b=NSButton(checkboxWithTitle:row.1,target:self,action:#selector(check))
 b.identifier=NSUserInterfaceItemIdentifier(row.0);b.state=(row.0=="login" ? SMAppService.mainApp.status == .enabled:prefs.bool(forKey:row.0)) ? .on:.off
 put(b,22,182-i*34,415)
 }
 label("Ручной режим   ·   ABC  ↔  Русская — ПК",65)
 put(NSButton(title:"Открыть «Универсальный доступ»",target:self,action:#selector(access)),18,26,305)
 NotificationCenter.default.addObserver(forName:NSWindow.didResignKeyNotification,object:w,queue:.main){_ in self.cancel()}
 }
 NSApp.activate(ignoringOtherApps:true);window?.makeKeyAndOrderFront(nil)
 }
}
let control=Controller()
if CommandLine.arguments.contains("--keys"){
 // Ignore remapped shortcuts without changing persistent user defaults.
 prefs.setVolatileDomain(["layout":"⌃Esc","source":"⇧⌘","case":"⌃⇧Esc"],forName:UserDefaults.argumentDomain)
 func key(_ t:CGEventType,_ code:CGKeyCode,_ flags:CGEventFlags)->Bool{
 let e=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:true)!
 e.flags=flags
 return control.event(t,e)
 }
 precondition(key(.keyDown,53,.maskControl) && control.busy)
 precondition(key(.keyUp,53,[]))
 precondition(!key(.keyDown,53,[]))
 precondition(!key(.keyDown,0,.maskControl))
 print("Ctrl+Esc OK");exit(0)
}
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
app.delegate=control
app.run()
