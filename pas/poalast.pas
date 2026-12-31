{ The last of the memory: "no memory" as an error that can be raised, and
  not the end of the process.

  FreePascal's raise takes a little memory itself (the exception's record,
  its stack frames). With none left that fails too, inside the raise, and
  the run time ends the process with exit code 217 and not a word: in a
  library, the host's (ytool found it in libpoa, 12/2026).

  Around the memory manager in place: a request it cannot serve is tried
  again after giving back what is only kept for speed (poasysmem's
  GiveBack: the Vorbis models), then, if small, served from PLACES places
  in the program's own data; else EOutOfMemory. The last RAISE_PLACES are
  only for threads on their way out with an error. The idea and the places
  are ytool's (common/MemLast.pas, MIT).

  A block of BIG bytes or more, if the manager in place is FreePascal's, is
  the system's own and goes back as soon as it is freed. FreePascal's heap
  serves later requests out of a large block given back, and one small one
  in it keeps it all: 136 MB of tables of a PNG cover's model stayed so, and
  the next cover, or the check, took as many again.

  Also a new thread's variables, which the run time takes without
  looking (poasysmem's RoomBegin).

  In a program's or a library's uses, after cthreads and poaheap and before
  every other unit of POA's: the blocks taken before are the old manager's
  either way. }
unit poalast;

{$mode objfpc}{$H+}

interface

{ For a library, at every way in from its host and before anything that
  uses the thread's variables (a try, a string, a dynamic array): whether
  this thread has them, or got them now. False: no memory for them, and
  the call has to end there. }
function ThreadReady: Boolean;

implementation

uses
  {$ifdef unix}ctypes,{$else}Windows,{$endif} SysUtils, poasysmem;

const
  PLACE_SIZE = 512;
  PLACES = 3072;
  RAISE_PLACES = 2048;
  CREDITS = 32;
  RAISES = 16;
  ROOM_SIZE = PLACES * PLACE_SIZE;

type
  TPlace = array[0..PLACE_SIZE - 1] of Byte;

var
  Old: TMemoryManager;
  OldIsRtl: Boolean;
  Room: array[0..PLACES] of TPlace;     { one more, to align the first }
  First, Past: PtrUInt;
  Taken: array[0..PLACES - 1] of LongInt;   { 0, or whose (Mine) }

threadvar
  { places of the last ones this thread may still take: set when it runs out of
    memory, for raising that error and for every step of its way out (on
    64-bit Windows each handler it passes asks again) }
  Credit: Integer;

function IsPlace(p: Pointer): Boolean; inline;
begin
  Result := (PtrUInt(p) >= First) and (PtrUInt(p) < Past);
end;

{ a free place among from..upto, for the thread `whose` }
function TakePlace(from, upto: Integer; whose: LongInt): Pointer;
var
  i: Integer;
begin
  for i := from to upto do
    if (Taken[i] = 0) and (InterlockedCompareExchange(Taken[i], whose, 0) = 0) then
      Exit(Pointer(First + PtrUInt(i) * PLACE_SIZE));
  Result := nil;
end;

{ how many of the last places a thread holds }
function Held(whose: LongInt): Integer;
var
  i: Integer;
begin
  Result := 0;
  for i := PLACES - RAISE_PLACES to PLACES - 1 do
    if Taken[i] = whose then Inc(Result);
end;

const
  BIG = PtrUInt(64) shl 20;
  BIGS = 16;                    { more at once are the manager's }

var
  BigHere: LongInt = 0;         { how many there are }
  BigIs: array[0..BIGS - 1] of record
    used: LongInt;
    p: PtrUInt;
    size: PtrUInt;
  end;

{ which one p is, or -1. Its own thread wrote it before p was anywhere }
function BigOf(p: Pointer): Integer; inline;
begin
  if (BigHere = 0) or (PtrUInt(p) and 4095 <> 0) or (p = nil) then Exit(-1);
  Result := BIGS - 1;
  while (Result >= 0) and (BigIs[Result].p <> PtrUInt(p)) do Dec(Result);
end;

{ size bytes of zeros, or nil: the manager is asked then }
function BigGet(size: PtrUInt): Pointer;
var
  i: Integer;
  n: PtrUInt;
begin
  Result := nil;
  if not OldIsRtl or (size < BIG) or (size > High(PtrInt) - 4095) then Exit;
  for i := 0 to BIGS - 1 do
    if InterlockedCompareExchange(BigIs[i].used, 1, 0) = 0 then
    begin
      { FreePascal's Interlocked... order nothing else on ARM: what the entry's
        last owner wrote has to be there before what is written now }
      ReadWriteBarrier;
      n := (size + 4095) and not PtrUInt(4095);
      Result := SysTake(n);
      if Result = nil then
      begin
        InterlockedExchange(BigIs[i].used, 0);
        Exit;
      end;
      BigIs[i].size := n;
      BigIs[i].p := PtrUInt(Result);
      InterlockedIncrement(BigHere);
      Exit;
    end;
end;

function BigFree(i: Integer): PtrUInt;
var
  p: Pointer;
begin
  p := Pointer(BigIs[i].p);
  Result := BigIs[i].size;
  BigIs[i].p := 0;
  InterlockedDecrement(BigHere);
  ReadWriteBarrier;
  InterlockedExchange(BigIs[i].used, 0);
  SysRelease(p, Result);
end;

{ the manager gave nothing }
function LastGet(size: PtrUInt): Pointer;
var
  whose: LongInt;
begin
  while GiveBack do
  begin
    Result := Old.GetMem(size);
    if Result <> nil then Exit;
  end;
  if size <= PLACE_SIZE then
  begin
    { this thread's number: where its variables are }
    whose := LongInt((PtrUInt(@Credit) shr 2) and $7FFFFFFF) or 1;
    Result := TakePlace(0, PLACES - RAISE_PLACES - 1, whose);
    if Result <> nil then Exit;
    { any error raised, not only this one (a damaged stream, another thread
      that stopped), takes a TExceptObject first and then its frames, and a
      failure there ends the process. By its size, it has a place too. Data
      may be of that size (a packet of 24 bytes, by the thousand): so only
      RAISES of them, and the next is refused as any other }
    if (Credit = 0) and (size = SizeOf(TExceptObject)) and (Held(whose) < RAISES) then Credit := 4;
    if Credit > 0 then
    begin
      Dec(Credit);
      Result := TakePlace(PLACES - RAISE_PLACES, PLACES - 1, whose);
      if Result <> nil then Exit;
    end;
  end;
  Result := nil;
  Refused(size);
  Credit := CREDITS;
  OutOfMemoryError;
end;

function LastFree(p: Pointer): PtrUInt;
begin
  InterlockedExchange(Taken[(PtrUInt(p) - First) div PLACE_SIZE], 0);
  Result := PLACE_SIZE;
end;

function MGet(size: PtrUInt): Pointer;
begin
  if size >= BIG then
  begin
    Result := BigGet(size);
    if Result <> nil then Exit;
  end;
  if Quiet <> 0 then QuietWait;
  Result := Old.GetMem(size);
  if Result = nil then Result := LastGet(size);
end;

function MFree(p: Pointer): PtrUInt;
var
  i: Integer;
begin
  i := BigOf(p);
  if i >= 0 then Exit(BigFree(i));
  if IsPlace(p) then Result := LastFree(p) else Result := Old.FreeMem(p);
end;

function MFreeSize(p: Pointer; size: PtrUInt): PtrUInt;
var
  i: Integer;
begin
  i := BigOf(p);
  if i >= 0 then Exit(BigFree(i));
  if IsPlace(p) then Result := LastFree(p) else Result := Old.FreeMemSize(p, size);
end;

function MAlloc(size: PtrUInt): Pointer;
begin
  if size >= BIG then
  begin
    Result := BigGet(size);
    if Result <> nil then Exit;
  end;
  if Quiet <> 0 then QuietWait;
  Result := Old.AllocMem(size);
  if Result = nil then
  begin
    Result := LastGet(size);
    FillChar(Result^, size, 0);
  end;
end;

function MSize(p: Pointer): PtrUInt;
var
  i: Integer;
begin
  i := BigOf(p);
  if i >= 0 then Exit(BigIs[i].size);
  if IsPlace(p) then Result := PLACE_SIZE else Result := Old.MemSize(p);
end;

{ The old block stays when there is no memory for the new one. FreePascal's
  own, told to return nil, frees it: so its steps are taken here, with the
  same sizes. }
function MRealloc(var p: Pointer; size: PtrUInt): Pointer;
var
  n, want: PtrUInt;
  q: Pointer;
  i: Integer;
begin
  if size = 0 then
  begin
    if p <> nil then MFree(p);
    p := nil;
    Exit(nil);
  end;
  if p = nil then
  begin
    p := MGet(size);
    Exit(p);
  end;
  want := size;
  i := BigOf(p);
  if i >= 0 then
  begin
    n := BigIs[i].size;
    if size <= n then
    begin
      { not for a little: growing again would copy it all }
      if n - size >= n div 8 then BigIs[i].size := SysCut(p, n, size);
      Exit(p);
    end;
  end
  else if IsPlace(p) then
  begin
    n := PLACE_SIZE;
    if size <= n then Exit(p);
  end
  else if OldIsRtl then
  begin
    if SysTryResizeMem(p, size) then Exit(p);
    n := Old.MemSize(p);
    if (n < 544) and (want < n * 2 + 32) then want := n * 2 + 32;
  end
  else
  begin
    { poaheap's: nil, and the block as it was, when there is no memory }
    if Old.ReAllocMem(p, size) <> nil then Exit(p);
    n := Old.MemSize(p);
  end;
  q := MGet(want);
  if n > size then n := size;
  Move(p^, q^, n);
  MFree(p);
  p := q;
  Result := q;
end;

{$ifdef windows}
{ The stack of the program's own threads, as its header says: what a thread
  gets when its size is what to commit and not what to reserve }
function ProgramStack: PtrUInt;
var
  h: PByte;
begin
  h := PByte(GetModuleHandle(nil));
  { SizeOfStackReserve: in both kinds of header, 72 bytes into the optional one }
  Result := PPtrUInt(h + PLongInt(h + 60)^ + 24 + 72)^;
end;
{$endif}

{ A new thread, with room for its stack and its variables, and the others'
  requests held until it has them (poasysmem's RoomBegin). Every thread of
  the program or library comes through here, the vendored codecs' too. No
  room: 0, which TThread makes EThread. }
type
  PStart = ^TStart;
  TStart = record
    f: TThreadFunc;
    p: Pointer;
    here, go: LongInt;
  end;

var
  OldBegin: TBeginThreadHandler;
  OldEvent: TRTLCreateEventHandler;

{$ifdef linux}
{ glibc loads libgcc_s the first time a thread of the process ends, and with
  no memory for it aborts the process. Its backtrace() loads the same, in
  the same place: called once, at the start. By name: other C libraries have
  neither }
function c_dlsym(h: Pointer; name: PAnsiChar): Pointer; cdecl; external 'dl' name 'dlsym';
function c_dlopen(name: PAnsiChar; flags: LongInt): Pointer; cdecl; external 'dl' name 'dlopen';

procedure LoadUnwinder;
type
  TBacktrace = function(buf: PPointer; n: LongInt): LongInt; cdecl;
var
  f: TBacktrace;
  b: array[0..3] of Pointer;
begin
  { before glibc 2.34 the two keep it apart: at least it is mapped }
  c_dlopen('libgcc_s.so.1', 2);
  Pointer(f) := c_dlsym(nil, 'backtrace');
  if Assigned(f) then f(@b[0], 4);
end;
{$endif}

function IsSet(var flag: LongInt): Boolean; inline;
begin
  Result := InterlockedCompareExchange(flag, 1, 1) <> 0;
end;

procedure WaitSet(var flag: LongInt);
var
  n: Integer;
begin
  n := 0;
  while not IsSet(flag) do
  begin
    Inc(n);
    if n < 50 then ThreadSwitch else Sleep(1);
  end;
end;

{ Windows gives a stack its memory a page at a time, as it grows, and a
  thread that asks for the next page when there is none is ended there with
  a stack overflow, 10 KB deep. What a call needs is taken now, while
  RoomBegin holds the others: STACK_AHEAD bytes below here, or what the
  stack has. False: there is no memory for them. }
function StackAhead: Boolean;
{$ifdef windows}
const
  STACK_AHEAD = 256 * 1024;
  PAGE = 4096;
var
  m, r: TMemoryBasicInformation;
  here, last, top: PtrUInt;
begin
  Result := True;
  here := PtrUInt(@m) and not PtrUInt(PAGE - 1);
  if VirtualQuery(@m, m, SizeOf(m)) = 0 then Exit;
  last := PtrUInt(m.AllocationBase) + 16 * PAGE;
  if here <= last then Exit;
  if here - last > STACK_AHEAD then last := here - STACK_AHEAD;
  { what is only reserved, from the stack's end up to its guard page }
  if VirtualQuery(m.AllocationBase, r, SizeOf(r)) = 0 then Exit;
  top := PtrUInt(r.BaseAddress) + r.RegionSize;
  if (r.State = MEM_RESERVE) and (top > last) then
    if VirtualAlloc(Pointer(last), top - last, MEM_COMMIT, PAGE_READWRITE) = nil then Exit(False);
  { in order, so that the guard page moves down with it }
  while here > last do
  begin
    Dec(here, PAGE);
    PLongInt(here)^ := 0;
  end;
end;
{$else}
begin
  Result := True;
end;
{$endif}

function Started(p: Pointer): PtrInt;
var
  s: TStart;
begin
  if StackAhead then InterlockedExchange(PStart(p)^.here, 1)
  else InterlockedExchange(PStart(p)^.here, 2);
  WaitSet(PStart(p)^.go);
  s := PStart(p)^;
  FreeMem(p);
  if s.here = 2 then Exit(0);
  Result := s.f(s.p);
end;

{ TJoinThread (POA's, PJA's and PPA's) makes its event before TThread's own
  Create: an error there and TThread's Destroy, which counts the threads,
  counts one that never was and takes down the lock all threads use. On
  Unix the event is a small block: from the places, if need be }
function MEvent: PRTLEvent;
begin
  if Credit < 8 then Credit := 8;
  Result := OldEvent();
end;

function MBegin(sa: Pointer; stackSize: PtrUInt; f: TThreadFunc; p: Pointer; flags: DWord;
  var id: TThreadID): TThreadID;
{$ifdef windows}
const
  CREATE_SUSPENDED = 4;
  STACK_SIZE_PARAM_IS_A_RESERVATION = $10000;
  STACK_COMMIT = 256 * 1024;
{$endif}
var
  s: PStart;
  start: DWord;
begin
  Result := TThreadID(0);
  id := TThreadID(0);
  s := GetMem(SizeOf(TStart));
  s^.f := f;
  s^.p := p;
  s^.here := 0;
  s^.go := 0;
  start := flags;
  {$ifdef windows} start := flags and not DWord(CREATE_SUSPENDED); {$endif}
  {$ifdef windows}
  { its first pages with the thread, or no thread: the run time's start uses
    more than the one page Windows gives, before StackAhead (PJA's way). The
    host's own calls run in as much. Not where the program's threads have
    16 MB (FreePascal's) and 32 bits of addresses }
  if {$ifdef cpu64} True {$else} ProgramStack <= 4 shl 20 {$endif} then
  begin
    stackSize := STACK_COMMIT;
    start := start and not DWord(STACK_SIZE_PARAM_IS_A_RESERVATION);
  end;
  {$endif}
  { what the run time asks for meanwhile is small: from the places, if need be }
  if Credit < 8 then Credit := 8;
  try
    if RoomBegin(stackSize + (1 shl 20)) then
    begin
      Result := OldBegin(sa, stackSize, @Started, s, start, id);
      if Result <> TThreadID(0) then WaitSet(s^.here);
    end;
  except
    { it raises before there is a thread }
    Result := TThreadID(0);
    id := TThreadID(0);
  end;
  RoomEnd;
  if Result = TThreadID(0) then
  begin
    FreeMem(s);
    Exit;
  end;
  {$ifdef windows}
  if s^.here = 2 then
  begin
    { no memory for its stack: it ends by itself }
    InterlockedExchange(s^.go, 1);
    CloseHandle(Result);
    id := TThreadID(0);
    Exit(TThreadID(0));
  end;
  { TThread starts its threads suspended: this one is, now that it has its
    variables, and goes on when it is resumed }
  if flags and CREATE_SUSPENDED <> 0 then SuspendThread(Result);
  {$endif}
  InterlockedExchange(s^.go, 1);
end;

type
  TKey = {$ifdef darwin}culong{$else}LongWord{$endif};
{$ifdef unix}
function pthread_key_create(key: Pointer; destroy: Pointer): LongInt; cdecl; external 'c';
function pthread_getspecific(key: TKey): Pointer; cdecl; external 'c';
function pthread_setspecific(key: TKey; value: Pointer): LongInt; cdecl; external 'c';
function pthread_key_delete(key: TKey): LongInt; cdecl; external 'c';
{$else}
function TlsAlloc: LongWord; stdcall; external 'kernel32';
function pthread_key_delete(key: TKey): LongBool; stdcall; external 'kernel32' name 'TlsFree';
function pthread_getspecific(key: TKey): Pointer; stdcall; external 'kernel32' name 'TlsGetValue';
function pthread_setspecific(key: TKey; value: Pointer): LongBool; stdcall; external 'kernel32' name 'TlsSetValue';
{$endif}

var
  seenKey: TKey;
  haveKey: Boolean = False;

threadvar
  seen: LongInt;

function ThreadReady: Boolean;
begin
  if haveKey and (pthread_getspecific(seenKey) <> nil) then Exit(True);
  Result := RoomBegin(1 shl 20) and StackAhead;
  if Result then begin
    seen := 1;
    if haveKey then pthread_setspecific(seenKey, @haveKey);
  end;
  RoomEnd;
end;

var
  tm: TThreadManager;
  mine: TMemoryManager;

initialization
  First := (PtrUInt(@Room) + PLACE_SIZE - 1) and not PtrUInt(PLACE_SIZE - 1);
  Past := First + ROOM_SIZE;
  GetMemoryManager(Old);
  OldIsRtl := Pointer(Old.GetMem) = Pointer(@SysGetMem);
  mine := Old;
  mine.GetMem := @MGet;
  mine.FreeMem := @MFree;
  mine.FreeMemSize := @MFreeSize;
  mine.AllocMem := @MAlloc;
  mine.MemSize := @MSize;
  mine.ReAllocMem := @MRealloc;
  { nil from the heap and not its own error, or it would raise it before
    asking here }
  ReturnNilIfGrowHeapFails := True;
  SetMemoryManager(mine);
  { the same manager but for that: neither stopped nor started again }
  GetThreadManager(tm);
  OldBegin := tm.BeginThread;
  tm.BeginThread := @MBegin;
  tm.InitManager := nil;
  OldEvent := tm.RTLEventCreate;
  tm.RTLEventCreate := @MEvent;
  SetThreadManager(tm);
  {$ifdef linux} LoadUnwinder; {$endif}
  {$ifdef unix}
  haveKey := pthread_key_create(@seenKey, nil) = 0;
  {$else}
  seenKey := TlsAlloc;
  haveKey := seenKey <> High(LongWord);
  {$endif}

finalization
  if haveKey then pthread_key_delete(seenKey);
  haveKey := False;
end.
