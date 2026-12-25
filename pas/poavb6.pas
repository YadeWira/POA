{ Format 6's Vorbis packets: poavb6.h, poavb6m.h and poavb6c.h (in
  poacore.c) read, model and write them whole; here, their memory and
  their calls.

  The model goes on from one stream of the file to the next. A stream's
  headers are read when its first audio packet comes, and one stream's at
  a time are kept: the streams are coded one after another. Integers only:
  the same bytes on every platform. }
unit poavb6;

{$I poa.inc}

interface

uses SysUtils, poacm;

type
  TVb6 = class
  private
    ModBuf, SetBuf: Pointer;
    Model, Setup: PByte;
    Id, Su: TBytes;               { the headers Setup was made from }
    First: Int64;                 { the memory a setup is tried with }
    Room: LongInt;                { the most bytes the packet checked takes coded }
  public
    Ready: Boolean;               { the headers were read: packets can be }
    constructor Create;
    destructor Destroy; override;
    { the stream's ident and setup headers; as the last ones, nothing is done }
    procedure SetHeaders(const aId, aSu: TBytes);
    { encoding: whether the packet is read to its end. Its symbols are kept
      for Encode, which is given the same packet }
    function Check(const pk: TBytes): Boolean;
    procedure Encode(var Ac: TArith; const pk: TBytes);
    { the packet's bytes at p, there until the next call, and their count }
    function Decode(var Ac: TArith; out p: PByte): LongInt;
  end;

implementation

const
  SETUP_FIRST = 1 shl 20;         { a setup's memory: tried with this or what the last one took, then 4 times as much }
  SETUP_MAX = 1 shl 27;

function poa_v6_size: Int64; cdecl; external;
procedure poa_v6_init(m: PByte); cdecl; external;
function poa_v6_setup(m, mem: PByte; cap: Int64; id: PByte; idn: LongInt; su: PByte; sun: LongInt): LongInt; cdecl; external;
function poa_v6_used(mem: PByte): Int64; cdecl; external;
function poa_v6_check(mem, p: PByte; n: LongInt): LongInt; cdecl; external;
function poa_v6_encode(m, mem: PByte; var a: TArCore; p: PByte; n: LongInt): LongInt; cdecl; external;
function poa_v6_decode(m, mem: PByte; var a: TArCore; out o: PByte): LongInt; cdecl; external;

function Align64(p: Pointer): PByte;
begin
  Result := PByte((PtrUInt(p) + 63) and not PtrUInt(63));
end;

function SameBytes(const a, b: TBytes): Boolean;
begin
  Result := (Length(a) = Length(b)) and ((Length(a) = 0) or (CompareByte(a[0], b[0], Length(a)) = 0));
end;

constructor TVb6.Create;
begin
  inherited Create;
  ModBuf := AllocMem(poa_v6_size + 64);
  Model := Align64(ModBuf);
  poa_v6_init(Model);
  First := SETUP_FIRST;
end;

destructor TVb6.Destroy;
begin
  if SetBuf <> nil then FreeMem(SetBuf);
  if ModBuf <> nil then FreeMem(ModBuf);
  inherited Destroy;
end;

procedure TVb6.SetHeaders(const aId, aSu: TBytes);
var
  cap: Int64;
  r: LongInt;
begin
  if (Id <> nil) and SameBytes(Id, aId) and SameBytes(Su, aSu) then Exit;
  Ready := False;
  Id := aId;
  Su := aSu;
  if (Length(Id) = 0) or (Length(Su) = 0) then Exit;
  cap := First;
  repeat
    if cap > SETUP_MAX then cap := SETUP_MAX;
    if SetBuf <> nil then FreeMem(SetBuf);
    SetBuf := nil;
    SetBuf := AllocMem(cap + 64);
    Setup := Align64(SetBuf);
    r := poa_v6_setup(Model, Setup, cap, @Id[0], Length(Id), @Su[0], Length(Su));
    if (r >= 0) or (cap = SETUP_MAX) then Break;
    cap := cap * 4;
  until False;
  First := poa_v6_used(Setup);
  if First < SETUP_FIRST then First := SETUP_FIRST;
  Ready := r = 1;
end;

function TVb6.Check(const pk: TBytes): Boolean;
begin
  Room := poa_v6_check(Setup, @pk[0], Length(pk));
  Result := Room > 0;
end;

procedure TVb6.Encode(var Ac: TArith; const pk: TBytes);
var
  ar: TArCore;
begin
  Ac.ToC(ar, Room);
  if poa_v6_encode(Model, Setup, ar, @pk[0], Length(pk)) = 0 then
    raise EPoaFormat.Create('a Vorbis packet was not coded');
  Ac.FromC(ar);
end;

function TVb6.Decode(var Ac: TArith; out p: PByte): LongInt;
var
  ar: TArCore;
begin
  p := nil;
  Ac.ToC(ar, 0);
  Result := poa_v6_decode(Model, Setup, ar, p);
  Ac.FromC(ar);
  if Result < 1 then raise EPoaFormat.Create('damaged stream (Vorbis packet)');
end;

end.
