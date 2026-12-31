unit poasysmem;

{ Memory from the system, not from FreePascal's heap: for what stays from
  one file to the next and any thread may use. A block of the heap belongs
  to the thread that took it: kept after that thread ends (a host's, in
  libpoa), the system does not get it back even when the library goes. }

{$I poa.inc}

interface

uses SysUtils;

{ zeros, aligned to a page: what is never touched takes no memory }
function SysZeros(size: SizeUInt): PByte;
procedure SysRelease(p: PByte; size: SizeUInt);
{ as SysZeros, but nil when there is no memory: nothing given back, nothing
  raised }
function SysTake(size: SizeUInt): PByte;
{ the end of one, from `keep` on, back to the system; what it holds now }
function SysCut(p: PByte; size, keep: SizeUInt): SizeUInt;
{ the same for a model used all over: on Linux in huge pages, where the system
  has them, for far fewer misses of the TLB (one used here and there would
  only take more memory). size: what SysRelease is to be given }
function SysHuge(var size: SizeUInt): PByte;

{ an array of n bytes, of any value: SetLength writes zeros all over it, and
  a long one then takes its memory before it is used }
function RawBytes(n: SizeInt): TBytes;

{ The run time takes a thread's variables from the system (some KB: a new
  thread's, and a host's thread's the first time it comes in; a program for
  Windows is the exception, there the system gives them) and what it does
  with no memory for them is end the process, or call itself until the
  stack is gone. RoomBegin asks for `size` bytes, gives them back and says
  whether they were there; until RoomEnd the other threads' requests that
  come through here and through poalast wait (QuietWait), so that they do
  not take them first. A host's own requests can still: the failure is left
  very rare, not impossible. Always both, whatever the answer. RoomBegin
  touches no thread variable. }
function RoomBegin(size: SizeUInt): Boolean;
procedure RoomEnd;
{ a moment, at most a few ms, while another thread is between the two }
procedure QuietWait;

type
  TGiveBack = function: Boolean;

var
  { > 0: a thread is between RoomBegin and RoomEnd }
  Quiet: LongInt = 0;
  { how many requests found no memory at all, in the whole process: what
    failed meanwhile, in a codec that says only "damaged", may be that }
  Refusals: LongInt = 0;
  { gives back some memory kept only for speed; False: there was none.
    Called from inside any request for memory, on any thread: it must not
    ask for any (poavb6 sets it) }
  OnGiveBack: TGiveBack = nil;

function GiveBack: Boolean;

const
  { a request larger than this may be one no moment has room for: a picture
    of hundreds of megapixels in a 32-bit process }
  ALWAYS_THERE = 64 shl 20;

threadvar
  { this thread's requests of no more than ALWAYS_THERE that found nothing:
    there is no memory now }
  ShortOf: LongInt;

{ a request for `size` bytes found nothing: counted }
procedure Refused(size: SizeUInt);

implementation

{$ifdef unix}uses BaseUnix;{$endif}
{$ifdef windows}uses Windows;{$endif}

procedure Refused(size: SizeUInt);
begin
  InterlockedIncrement(Refusals);
  if size <= ALWAYS_THERE then Inc(ShortOf);
end;

function GiveBack: Boolean;
begin
  Result := (OnGiveBack <> nil) and OnGiveBack();
end;

{$ifdef unix}
{ libc's: they keep errno where the thread always has it. FreePascal's is
  one of the variables in question }
function c_mmap(p: Pointer; size: SizeUInt; prot, flags, fd: LongInt; ofs: PtrInt): Pointer; cdecl;
  external 'c' name 'mmap';
function c_munmap(p: Pointer; size: SizeUInt): LongInt; cdecl; external 'c' name 'munmap';
function c_self: PtrUInt; cdecl; external 'c' name 'pthread_self';
function c_usleep(us: LongWord): LongInt; cdecl; external 'c' name 'usleep';

function Probe(size: SizeUInt): Boolean;
var
  p: Pointer;
begin
  p := c_mmap(nil, size, PROT_READ or PROT_WRITE, MAP_PRIVATE or MAP_ANONYMOUS, -1, 0);
  Result := p <> Pointer(-1);
  if Result then c_munmap(p, size);
end;

procedure Nap;
begin
  c_usleep(20);
end;

procedure Settle;
begin
  c_usleep(200);
end;
{$else}
function c_self: PtrUInt; inline;
begin
  Result := GetCurrentThreadId;
end;

function Probe(size: SizeUInt): Boolean;
var
  p: Pointer;
begin
  p := VirtualAlloc(nil, size, MEM_COMMIT or MEM_RESERVE, PAGE_READWRITE);
  Result := p <> nil;
  if Result then VirtualFree(p, 0, MEM_RELEASE);
end;

procedure Nap;
begin
  Windows.Sleep(0);
end;

procedure Settle;
begin
  Windows.Sleep(2);
end;
{$endif}

const
{$ifdef linux}
  { glibc keeps this much of a process's addresses for a thread's malloc the
    first time it asks, and does without when it cannot }
  ARENA = 64 shl 20;
  HOLD = ARENA div 2;
  HOLDS = 6;
  PLENTY = HOLDS * HOLD;
{$else}
  PLENTY = 64 shl 20;
{$endif}

var
  gate: LongInt = 0;
  owner: PtrUInt = 0;     { whose turn it is, while Quiet > 0 }
{$ifdef linux}
  held: array[1..HOLDS] of Pointer;    { HOLD bytes each, from RoomBegin to RoomEnd }

{ addresses alone: only a limit on those (RLIMIT_AS) counts them }
function Addresses(size: SizeUInt): Pointer;
begin
  Result := c_mmap(nil, size, PROT_NONE, MAP_PRIVATE or MAP_ANONYMOUS, -1, 0);
  if Result = Pointer(-1) then Result := nil;
end;

{ A new thread's malloc comes before its variables, and other threads' at any
  time: with a few MB more than an arena left, one took what was asked for
  here. So, addresses taken until no arena fits, and more than HOLD left }
procedure NoArena;
var
  i: Integer;
  p: Pointer;
begin
  for i := 1 to HOLDS do
  begin
    p := Addresses(ARENA);
    if p = nil then Exit;
    c_munmap(p, ARENA);
    held[i] := Addresses(HOLD);
  end;
end;
{$endif}

function RoomBegin(size: SizeUInt): Boolean;
begin
  while InterlockedExchange(gate, 1) <> 0 do Nap;
  owner := c_self;
  InterlockedIncrement(Quiet);
  { plenty: nobody can take it all meanwhile }
  if Probe(size + PLENTY) then Exit(True);
  { little left: the requests already on their way first, then what is there }
  Settle;
  repeat
    Result := Probe(size);
  until Result or not GiveBack;
  if not Result then InterlockedIncrement(Refusals);
{$ifdef linux}
  if Result then NoArena;
{$endif}
end;

procedure RoomEnd;
{$ifdef linux}
var
  i: Integer;
{$endif}
begin
{$ifdef linux}
  for i := 1 to HOLDS do
    if held[i] <> nil then
    begin
      c_munmap(held[i], HOLD);
      held[i] := nil;
    end;
{$endif}
  InterlockedDecrement(Quiet);
  InterlockedExchange(gate, 0);
end;

procedure QuietWait;
var
  i: Integer;
begin
  if owner = c_self then Exit;
  for i := 1 to 100 do
  begin
    if Quiet = 0 then Exit;
    Nap;
  end;
end;

function Ask(size: SizeUInt): PByte;
begin
{$ifdef windows}
  Result := VirtualAlloc(nil, size, MEM_COMMIT or MEM_RESERVE, PAGE_READWRITE);
{$else}
  Result := Fpmmap(nil, size, PROT_READ or PROT_WRITE, MAP_PRIVATE or MAP_ANONYMOUS, -1, 0);
  if Result = PByte(-1) then Result := nil;
{$endif}
end;

function SysZeros(size: SizeUInt): PByte;
begin
  if Quiet <> 0 then QuietWait;
  repeat
    Result := Ask(size);
  until (Result <> nil) or not GiveBack;
  if Result = nil then
  begin
    Refused(size);
    OutOfMemoryError;
  end;
end;

function SysHuge(var size: SizeUInt): PByte;
{$ifdef linux}
const
  HUGE = 2 shl 20;
var
  over: SizeUInt;
{$endif}
begin
{$ifdef linux}
  { from a multiple of 2 MB to another: 2 MB more, and what is over at both
    ends given back. Never all of it, to ask again: a RoomBegin of another
    thread would find room that is then taken }
  if Quiet <> 0 then QuietWait;
  size := (size + HUGE - 1) and not SizeUInt(HUGE - 1);
  Result := Ask(size + HUGE);
  if Result <> nil then
  begin
    over := SizeUInt(-PtrInt(Result)) and (HUGE - 1);
    if over > 0 then Fpmunmap(Result, over);
    Inc(Result, over);
    Fpmunmap(Result + size, HUGE - over);
    Exit;
  end;
{$endif}
  Result := SysZeros(size);
end;

procedure SysRelease(p: PByte; size: SizeUInt);
begin
  if p = nil then Exit;
{$ifdef windows}
  if size > 0 then VirtualFree(p, 0, MEM_RELEASE);
{$else}
  Fpmunmap(p, size);
{$endif}
end;

function SysTake(size: SizeUInt): PByte;
begin
  if Quiet <> 0 then QuietWait;
  Result := Ask(size);
end;

function SysCut(p: PByte; size, keep: SizeUInt): SizeUInt;
begin
  Result := (keep + 4095) and not SizeUInt(4095);
{$ifdef windows}
  if (Result < size) and not VirtualFree(p + Result, size - Result, MEM_DECOMMIT) then Result := size;
{$else}
  { a system of larger pages refuses a cut inside one }
  if (Result < size) and (Fpmunmap(p + Result, size - Result) <> 0) then Result := size;
{$endif}
  if Result > size then Result := size;
end;

type
  { what the run time keeps before an array's first element }
  PArrayHead = ^TArrayHead;
  TArrayHead = record
    refs: PtrInt;
    high: SizeInt;
  end;

var
  HeadKnown: Boolean = False;   { it is so in this compiler's }

function RawBytes(n: SizeInt): TBytes;
var
  p: PArrayHead;
begin
  Result := nil;
  if (n < 1 shl 16) or not HeadKnown then
  begin
    SetLength(Result, n);
    Exit;
  end;
  p := GetMem(SizeOf(TArrayHead) + n);
  p^.refs := 1;
  p^.high := n - 1;
  Pointer(Result) := p + 1;
end;

procedure LookAtHead;
var
  a, b: TBytes;
  p: PArrayHead;
begin
  a := nil;
  SetLength(a, 5);
  b := a;
  p := PArrayHead(Pointer(a)) - 1;
  HeadKnown := (p^.refs = 2) and (p^.high = 4) and (Length(b) = 5);
end;

initialization
  LookAtHead;
end.
