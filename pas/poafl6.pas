{ Format 6's FLAC frames: poafl6.h, which reads, codes and writes them
  whole. This unit holds a stream's state. }
unit poafl6;

{$I poa.inc}

interface

uses SysUtils, poacm, poasysmem;

type
  TFl6 = class
    Channels, Bps: Integer;
    constructor Create(AChannels, ABps: Integer);
    destructor Destroy; override;
    { the frame at P, of Len bytes at most: its size; 0: not one for this
      model }
    function Read(P: PByte; Len: SizeInt): SizeInt;
    { of the frame read, whether most of its residuals are zero (chip music,
      say): the older model is better at those }
    function Still: Boolean;
    { the frame read, coded; or one decoded, and Pk set to its bytes (Most:
      no more than these; Raises EPoaFormat) }
    procedure Encode(var Ac: TArith);
    procedure Decode(var Ac: TArith; var Pk: TBytes; Most: SizeInt);
    { the number of the frame before, kept in step with the older reader's;
      SetLast(0, -1): none, a new stream }
    procedure Last(out Num: Int64; out Block: LongInt);
    procedure SetLast(Num: Int64; Block: LongInt);
  private
    HistMem, S: Pointer;
    Size, HistSize: SizeInt;
    procedure Room;
  end;

{ The length of the FLAC frame at P[0..Len-1], both its CRCs right, when it is
  one that needs nothing more to be told; 0: none, or for poaflac to say. }
function Fl6Span(P: PByte; Len: SizeInt; Bps: Integer): SizeInt;

implementation

function poa_fl6_span(p: PByte; n: PtrInt; depth: LongInt): PtrInt; cdecl; external;
function poa_fl6_size(nch: LongInt): Int64; cdecl; external;
procedure poa_fl6_init(s: Pointer; nch, bps: LongInt); cdecl; external;
function poa_fl6_read(s: Pointer; p: PByte; n: PtrInt; sbps: LongInt): PtrInt; cdecl; external;
function poa_fl6_write(s: Pointer; p: PByte; cap: PtrInt): PtrInt; cdecl; external;
procedure poa_fl6_frame(s: Pointer; var a: TArCore; sbps: LongInt); cdecl; external;
procedure poa_fl6_samples(s: Pointer; var a: TArCore); cdecl; external;
function poa_fl6_zeros(s: Pointer): LongInt; cdecl; external;
function poa_fl6_few(s: Pointer; h: PWord): LongInt; cdecl; external;
function poa_fl6_hist(s: Pointer): Int64; cdecl; external;
function poa_fl6_histmost(s: Pointer): Int64; cdecl; external;
procedure poa_fl6_sethist(s: Pointer; p: Pointer; bytes, apart: Int64); cdecl; external;
procedure poa_fl6_last(s: Pointer; out num: Int64; out bs: LongInt); cdecl; external;
procedure poa_fl6_setlast(s: Pointer; num: Int64; bs: LongInt); cdecl; external;
function poa_fl6_most(s: Pointer): Int64; cdecl; external;
function poa_fl6_room(s: Pointer): Int64; cdecl; external;
procedure poa_fl6_once; cdecl; external;

function Fl6Span(P: PByte; Len: SizeInt; Bps: Integer): SizeInt;
begin
  Result := poa_fl6_span(P, Len, Bps);
end;

constructor TFl6.Create(AChannels, ABps: Integer);
begin
  inherited Create;
  Channels := AChannels;
  Bps := ABps;
  { of the system: most of it is room for blocks of 65535 samples }
  Size := poa_fl6_size(AChannels);
  S := SysZeros(Size);
  poa_fl6_init(S, AChannels, ABps);
end;

destructor TFl6.Destroy;
begin
  SysRelease(HistMem, HistSize);
  SysRelease(S, Size);
  inherited Destroy;
end;

function TFl6.Read(P: PByte; Len: SizeInt): SizeInt;
begin
  Result := poa_fl6_read(S, P, Len, Bps);
end;

function TFl6.Still: Boolean;
var h: array[0..8191] of Word;
begin
  Result := (poa_fl6_zeros(S) > 210) or (poa_fl6_few(S, @h[0]) <> 0);
end;

{ Windows counts what is asked for, used or not }
{$if defined(CPU64) and not defined(windows)}{$define FL6_ONCE}{$endif}
procedure TFl6.Room;
var n: Int64; {$ifndef FL6_ONCE}p: Pointer;{$endif}
begin
  n := poa_fl6_hist(S);
  if n = 0 then Exit;
{$ifdef FL6_ONCE}
  { there is address space: the most it may have, and no copies }
  if HistMem = nil then
  begin
    HistSize := poa_fl6_histmost(S);
    HistMem := SysZeros(HistSize);
  end;
  poa_fl6_sethist(S, HistMem, n, HistSize);
{$else}
  p := SysZeros(n);
  poa_fl6_sethist(S, p, n, 0);
  SysRelease(HistMem, HistSize);
  HistMem := p;
  HistSize := n;
{$endif}
end;

procedure TFl6.Encode(var Ac: TArith);
var ar: TArCore;
begin
  Room;
  Ac.ToC(ar, poa_fl6_room(S));
  poa_fl6_frame(S, ar, Bps);
  if ar.Bad = 0 then poa_fl6_samples(S, ar);
  if ar.Bad <> 0 then raise EPoaFormat.Create('a FLAC frame did not go through its model');
  Ac.FromC(ar);
end;

procedure TFl6.Decode(var Ac: TArith; var Pk: TBytes; Most: SizeInt);
var ar: TArCore; cap, n: SizeInt;
begin
  Ac.ToC(ar, 0);
  poa_fl6_frame(S, ar, Bps);
  if ar.Bad = 0 then
  begin
    Room;
    poa_fl6_samples(S, ar);
  end;
  if ar.Bad <> 0 then raise EPoaFormat.Create('damaged stream (FLAC frame)');
  Ac.FromC(ar);
  cap := poa_fl6_most(S);
  repeat
    if cap > Most then cap := Most;
    SetLength(Pk, 0);
    SetLength(Pk, cap);
    n := poa_fl6_write(S, PByte(Pk), cap);
    if (n > 0) or (cap = Most) then Break;
    cap := cap * 4;
  until False;
  if n <= 0 then raise EPoaFormat.Create('damaged stream (FLAC frame)');
  SetLength(Pk, n);
end;

procedure TFl6.Last(out Num: Int64; out Block: LongInt);
begin
  poa_fl6_last(S, Num, Block);
end;

procedure TFl6.SetLast(Num: Int64; Block: LongInt);
begin
  poa_fl6_setlast(S, Num, Block);
end;

initialization
  if HaveCpu then poa_fl6_once;
end.
