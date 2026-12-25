{ Format 6's model for the symbols of Opus frames: poaop6.h and poaop6c.h
  (in poacore.c); here, its memory and which of its coders takes a symbol.

  As poaopmodel's, it hears each symbol of a frame from the reader (poaopus,
  poasilk) as the frame is read, or gives it as the frame is written back.
  Besides, the reader tells it what the symbols mean (TOpCoder.Ox): from
  them it follows the bands' energies and shapes, in integers, and predicts
  the next frame's. Integers only: the same bytes on every platform. }
unit poaop6;

{$I poa.inc}

interface

uses SysUtils, poacm, poaopus;

type
  { poaop6.h's O6Sym }
  TO6Sym = record
    Y: PLongInt;
    Band, Depth, N, K: LongInt;
    El, Info, Nb, Kind, Param, Prev, Last, Fl16, Val: LongInt;
    Range: LongWord;
    Icdf: PByte;
  end;

  TOp6Model = class(TOpHook)
  private
    Buf: Pointer;
    G: TO6Sym;
    PrevSym: array[0..4095] of LongInt;       { the last value, by element, band and info }
    LastInFrame: array[TOpElem] of LongInt;   { the element's last symbol in this frame }
  public
    Ac: ^TArith;
    M: Pointer;                    { the C side's, for TOpCoder.Ox }
    constructor Create;
    destructor Destroy; override;
    procedure Sym(Coder: TOpCoder; El: TOpElem; Band, Info: Integer;
      Range: LongWord; var V: LongInt); override;
    procedure Pulses(Coder: TOpCoder; Band, Depth, N, K: Integer;
      var Y: array of LongInt); override;
    procedure StartFrame(Coder: TOpCoder); override;
  end;

implementation

uses poaopmodel;

function poa_o6_size: Int64; cdecl; external;
procedure poa_o6_init(m: Pointer; v: PQWord); cdecl; external;
procedure poa_o6_theta(m: Pointer; var a: TArCore; var g: TO6Sym); cdecl; external;
procedure poa_o6_coarse(m: Pointer; var a: TArCore; b, c: LongInt; var v: LongInt); cdecl; external;
procedure poa_o6_fine(m: Pointer; var a: TArCore; b, c, bits: LongInt; var v: LongInt); cdecl; external;
procedure poa_o6_dyn(m: Pointer; var a: TArCore; b, more, logp: LongInt; var v: LongInt); cdecl; external;
procedure poa_o6_shell(m: Pointer; var a: TArCore; icdf: PByte; lev, p: LongInt; gx: PLongInt; var v: LongInt); cdecl; external;
procedure poa_o6_sksign(m: Pointer; var a: TArCore; j, info, icdf0: LongInt; var v: LongInt); cdecl; external;
procedure poa_o6_sym(m: Pointer; var a: TArCore; var g: TO6Sym; ncx: LongInt; gx: PLongWord; nx: PLongInt); cdecl; external;
procedure poa_o6_pulses(m: Pointer; var a: TArCore; var g: TO6Sym); cdecl; external;

constructor TOp6Model.Create;
begin
  inherited Create;
  Buf := AllocMem(poa_o6_size + 64);
  M := Pointer((PtrUInt(Buf) + 63) and not PtrUInt(63));
  poa_o6_init(M, OpVectors);
end;

destructor TOp6Model.Destroy;
begin
  if Buf <> nil then FreeMem(Buf);
  inherited Destroy;
end;

procedure TOp6Model.StartFrame(Coder: TOpCoder);
begin
  FillChar(LastInFrame, SizeOf(LastInFrame), 0);
end;

procedure TOp6Model.Sym(Coder: TOpCoder; El: TOpElem; Band, Info: Integer;
  Range: LongWord; var V: LongInt);
var
  ar: TArCore;
  key: Integer;
begin
  if El = oeCoarse then
  begin
    { libopus's own never go this far: its pdf ends before }
    if not Coder.Encoding and (Abs(V) > 199) then raise EOpus.Create('coarse energy out of range');
    { a decision more a step }
    Ac^.ToC(ar, 512);
    poa_o6_coarse(M, ar, Band, Info, V);
    Ac^.FromC(ar);
    Exit;
  end;
  if (Range < 2) or (Range > 65536) then raise EOpus.Create('symbol range');
  { no more than 16 decisions, of 12 bits the dearest }
  Ac^.ToC(ar, 64);
  G.Band := Band;
  G.Range := Range;
  G.Nb := BsrDWord(Range - 1) + 1;
  G.Kind := Ord(Coder.PdfKind);
  G.Val := V;
  case El of
    oeTheta: begin poa_o6_theta(M, ar, G); V := G.Val; end;
    oeFine: poa_o6_fine(M, ar, Band, Info and 1, Info shr 1, V);
    oeDynalloc: poa_o6_dyn(M, ar, Band, Info, Coder.PdfParam, V);
    oeSkSign: poa_o6_sksign(M, ar, Band, Info, Coder.PdfIcdf[0], V);
  else
    if (El = oeSkShell) and (Coder.NCx = 8) then
      poa_o6_shell(M, ar, Coder.PdfIcdf, Band, LongInt(Range) - 1, @Coder.Gx[0], V)
    else
    begin
      key := ((Ord(El) * 32 + (Band + 1)) * 8 + (Info and 7)) and 4095;
      G.El := Ord(El);
      G.Info := Info;
      G.Param := Coder.PdfParam;
      G.Icdf := Coder.PdfIcdf;
      G.Prev := PrevSym[key];
      G.Last := LastInFrame[El];
      G.Fl16 := Coder.FrameLen div 16;
      poa_o6_sym(M, ar, G, Coder.NCx, @Coder.Cx[0], @Coder.Nx[0]);
      V := G.Val;
      PrevSym[key] := V;
      LastInFrame[El] := V;
    end;
  end;
  Ac^.FromC(ar);
end;

procedure TOp6Model.Pulses(Coder: TOpCoder; Band, Depth, N, K: Integer; var Y: array of LongInt);
var
  ar: TArCore;
begin
  G.Band := Band;
  G.Depth := Depth;
  G.N := N;
  G.K := K;
  G.Y := @Y[0];
  { at most N + K decisions and K signs, of 12 bits the dearest }
  Ac^.ToC(ar, 2 * (N + 2 * K) + 64);
  poa_o6_pulses(M, ar, G);
  Ac^.FromC(ar);
end;

end.
