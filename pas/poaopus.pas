{ Opus (RFC 6716): the packet framing, and the CELT layer read down to the
  symbols it carries (flags, coarse energy, tf changes, allocation choices,
  fine energy bits, band splits and pulse vectors), without decoding any
  audio.

  The CELT reader is written once and works in both directions through a
  TOpCoder: reading a frame, the coder takes each symbol from the packet's
  range decoder; writing one, it puts the symbol it is given into a range
  encoder. Decoder and encoder keep the same range and bit count, so every
  budget test the reader makes (ec_tell) comes out the same both ways.
  A hook sees every symbol: the model codes it there.

  The range coder, the CELT bit allocation and the band splitting follow
  libopus 1.5.2 (celt/entdec.c, entenc.c, laplace.c, cwrs.c, rate.c,
  bands.c, quant_bands.c, celt_decoder.c), which is
  Copyright (c) 2001-2023 Xiph.Org Foundation, Skype Limited, Octasic,
  Jean-Marc Valin, Timothy B. Terriberry, CSIRO, Gregory Maxwell,
  Mark Borgerding, Erik de Castro Lopo, Mozilla, Amazon,
  under the BSD licence in doc/opus-COPYING. Only the parts that decide
  which symbols a frame holds are here. }
unit poaopus;

{$I poa.inc}
{ POA_FAST: the release build, without range and overflow checks: the tests
  keep them. Every index is a band, or a symbol below its range, or bounded
  by the frame's 1275 bytes, whatever the bytes are. }
{$ifdef POA_FAST}
  {$R-}{$Q-}
{$endif}

interface

uses SysUtils, poacm;

const
  CELT_NB = 21;            { bands }
  OP_MAX_FRAME = 1275;     { bytes in one frame }
  OP_MAX_N = 176;          { coefficients in one band (20 ms, last band) }

type
  { What a symbol is, for the model. }
  TOpElem = (oeSilence, oePfOn, oePfOctave, oePfPeriod, oePfGain, oePfTapset,
    oeTransient, oeIntra, oeCoarse, oeCoarseSmall, oeCoarseBit, oeTf, oeTfSelect,
    oeSpread, oeDynalloc, oeTrim, oeSkip, oeIntensity, oeDual, oeFine,
    oeTheta, oeInv, oeSign1, oeSideSign, oePulses, oeAntiCollapse, oeFinal,
    { SILK (poasilk), after the CELT ones so that theirs keep their numbers }
    oeSkVad, oeSkLbrr, oeSkLbrrFlags, oeSkStJoint, oeSkSt3, oeSkSt5, oeSkMidOnly,
    oeSkType, oeSkGainMsb, oeSkGainLsb, oeSkGainDelta, oeSkNlsf1, oeSkNlsf2,
    oeSkNlsfExt, oeSkInterp, oeSkPitchDelta, oeSkPitchHigh, oeSkPitchLow,
    oeSkContour, oeSkPer, oeSkLtp, oeSkLtpScale, oeSkSeed, oeSkRate, oeSkBlock,
    oeSkBlockMore, oeSkShell, oeSkLsb, oeSkSign,
    { hybrid and SILK packets: the redundant CELT frame's flags and size }
    oeRedundancy, oeCeltToSilk, oeRedBytes);

  TOpCoder = class;

  { Sees every symbol. Reading (Coder.Encoding = False) V holds the symbol
    read; writing, the hook must set it. Range: the symbol's alphabet is
    0..Range-1 (for oeCoarse, a signed value with no fixed bound: Range = 0).
    Band is the band (or -1), Info a further context (channel, depth). }
  TOpHook = class
    procedure Sym(Coder: TOpCoder; El: TOpElem; Band, Info: Integer;
      Range: LongWord; var V: LongInt); virtual; abstract;
    { Pulse vector of N coefficients with K pulses in all. }
    procedure Pulses(Coder: TOpCoder; Band, Depth, N, K: Integer;
      var Y: array of LongInt); virtual; abstract;
    { before each frame }
    procedure StartFrame(Coder: TOpCoder); virtual;
    { the model's arithmetic coder, for what poacore.c codes whole (TOpCoder.Shells) }
    procedure ToC(out ar: TArCore; room: SizeInt); virtual;
    procedure FromC(const ar: TArCore); virtual;
  end;

  EOpus = class(Exception);

  { The pdf the original coder used for the symbol being coded, for the model. }
  TOpPdf = (pkUniform, pkLogp, pkIcdf, pkStep, pkTri);

  { what the SILK reader remembers for format 6's model, by channel }
  TSkHist = record
    HGainAt: array[0..3] of LongInt;   { this frame's gains }
    HLagHi, HLagLo, HG, HDG, HSig, HCb1, HLag, HContour, HPer: LongInt;
    HLtp: array[0..3] of LongInt;
    HIx: array[0..15] of LongInt;
    HP: array[0..640] of LongInt;     { the sum of the magnitudes before each place: the last frame, this one }
    HSums: array[0..39] of LongInt;   { the blocks' sums: the last frame, this one }
  end;

const
  { the bytes of a TSkHist before its magnitudes: what the indices say }
  SK_IDX = (4 + 9 + 4 + 16) * SizeOf(LongInt);

type
  { poaop6c.h's O6Ec: the range coder's state }
  TOpEc = record
    Rng, Val, Ext, Offs, EndOffs, Storage: LongWord;
    Rem, NbitsTotal, Err, Enc: LongInt;
    Buf: PByte;
  end;

  PArCore = ^TArCore;

  { poaop6c.h's O6Shell }
  TOpShell = record
    M: Pointer;
    A: PArCore;
    E, S: ^TOpEc;
    Tape, Known: PByte;
    Code: PPByte;
    Ofs: PByte;
    Q, Hp: PLongInt;
    Ty, Lag: LongInt;
  end;

  TOpCoder = class
  public
    { SILK's histories: of each channel's frames, then of its LBRR ones; the
      last packet's frames, which the LBRR ones repeat; what tells the LBRR
      contexts from the others }
    Sk: array[0..3] of TSkHist;
    SkOld: array[0..1, 0..2, 0..SK_IDX - 1] of Byte;
    Salt: LongWord;
    { the contexts of the next symbol, when its reader has better ones }
    NCx: LongInt;
    Cx: array[0..5] of LongWord;
    Nx: array[0..3] of LongInt;
    Encoding: Boolean;
    Hook: TOpHook;
    PdfKind: TOpPdf;
    PdfParam: Integer;               { pkLogp: logp; pkIcdf: ftb; pkStep, pkTri: qn }
    PdfIcdf: PByte;
    { range coder state, as ec_ctx }
    Buf: array[0..OP_MAX_FRAME - 1] of Byte;
    Storage, EndOffs, EndWindow: LongWord;
    { the frame's size, the same both ways (Storage is the encoder's room,
      which for a SILK-only frame is more than the frame: see poasilk) }
    FrameLen: LongWord;
    NendBits, NbitsTotal: LongInt;
    Offs, Rng, Val, Ext: LongWord;
    Rem: LongInt;
    Err: Boolean;
    { per-frame facts the model may use }
    LM, Chans, StartBand, EndBand: Integer;
    Ox: Pointer;                     { format 6's model (poaop6), which follows the frame; nil: none }
    { reading: the encoder that writes the same symbols beside it (CeltRoundTrip); nil: none.
      Both have the same Rng at every symbol }
    Sh: TOpCoder;
    { what IcdfP read, kept by a check, and given to the reader that comes
      next to the same frame, which need not look for it; nil: none }
    Tape: array of Byte;
    TapeN: SizeInt;
    Known: PByte;
    destructor Destroy; override;
    procedure Ctx6(a, b, c, d, e, f: LongInt);
    procedure InitDecode(const Data; Len: Integer);
    procedure InitEncode(Len: Integer);
    procedure Done;        { encoder: ec_enc_done }
    function Tell: LongInt;
    function TellFrac: LongWord;
    { The symbol operations of the CELT reader. }
    function BitLogp(El: TOpElem; Band, Info: Integer; Logp: Integer): Integer;
    function Icdf(El: TOpElem; Band, Info: Integer; const T: array of Byte; Ftb: Integer): Integer;
    { the same with the table given as its first entry and its length (a
      table that starts inside another, as SILK's) }
    function IcdfP(El: TOpElem; Band, Info: Integer; T: PByte; N, Ftb: Integer): Integer;
    function UInt(El: TOpElem; Band, Info: Integer; Ft: LongWord): LongWord;
    function Bits(El: TOpElem; Band, Info: Integer; N: Integer): LongWord;
    function Laplace(Band, Info: Integer; Fs, Decay: LongWord): LongInt;
    function ThetaStep(Band, Info: Integer; Qn: Integer): Integer;
    function ThetaTri(Band, Info: Integer; Qn: Integer): Integer;
    procedure PulseVec(Band, Depth, N, K: Integer; var Y: array of LongInt);
    { SILK's shell blocks: of P[i] pulses, Count of them, by poacore.c: with
      format 6's model (Model) or in a check. G: its tables, Q, Hp, Ty and
      Lag, the rest set here }
    procedure Shells(var G: TOpShell; Model: Boolean; const P: array of Integer; Count: Integer);
    { the same for N signs of the kind J, Info }
    procedure Signs(J, Info: Integer; Icdf0: Byte; N: Integer);
  private
    procedure ToEc(out E: TOpEc);
    procedure FromEc(const E: TOpEc);
    procedure ToShell(var G: TOpShell; Model: Boolean; Room: SizeInt; out E, S: TOpEc; out ar: TArCore);
    procedure FromShell(const G: TOpShell);
    { decoder }
    function ReadByte: Integer;
    function ReadByteFromEnd: Integer;
    procedure DNormalize;
    function DDecode(Ft: LongWord): LongWord;
    function DDecodeBin(B: Integer): LongWord;
    procedure DUpdate(Fl, Fh, Ft: LongWord);
    function DBits(N: Integer): LongWord;
    function DUInt(Ft: LongWord): LongWord;
    { encoder }
    procedure WriteByte(V: LongWord);
    procedure WriteByteAtEnd(V: LongWord);
    procedure CarryOut(C: LongInt);
    procedure ENormalize;
    procedure EEncode(Fl, Fh, Ft: LongWord);
    procedure EEncodeBin(Fl, Fh: LongWord; B: Integer);
    procedure EBits(V: LongWord; N: Integer);
    procedure EUInt(V, Ft: LongWord);
    procedure SymHook(El: TOpElem; Band, Info: Integer; Range: LongWord; var V: LongInt);
  end;

  { Framing of an Opus packet (RFC 6716, 3.2). }
  TOpFrames = record
    Toc: Byte;
    Count: Integer;
    HeadLen: Integer;                 { TOC and the size bytes, before the first frame }
    Offs, Lens: array[0..47] of Integer;
    PadLen: Integer;                  { bytes of padding after the last frame }
  end;

{ False if the packet is not valid framing. }
function OpusFrames(const P: array of Byte; Len: Integer; out F: TOpFrames): Boolean;

{ Mode facts from the TOC byte. }
function OpusIsCelt(Toc: Byte): Boolean;
function OpusCeltLM(Toc: Byte): Integer;
function OpusCeltEnd(Toc: Byte): Integer;
function OpusStereo(Toc: Byte): Boolean;

{ Reads (or writes) one CELT-only frame through C, which must be set up
  with InitDecode or InitEncode and its LM, Chans, StartBand, EndBand. }
procedure CeltFrame(C: TOpCoder);

{ Sets up C for a CELT-only frame of the packet whose TOC is Toc. }
procedure CeltSetup(C: TOpCoder; Toc: Byte);

{ True if the CELT-only frame Data[0..Len-1] is read to its end and written
  back the same, byte for byte: then the model can carry it. Never raises.
  C: a coder for such checks only, kept from one frame to the next. }
function CeltRoundTrip(const Data; Len: Integer; Toc: Byte; C: TOpCoder): Boolean;

{ The same for other readers of frames: C, with an encoder beside it, starts
  to read Data[0..Len-1]; Room: the encoder's. Then whether it wrote its
  first Len bytes the same. }
procedure CheckStart(C: TOpCoder; const Data; Len, Room: Integer);
function CheckEnd(C: TOpCoder; const Data; Len: Integer): Boolean;

implementation

{$I poaceltab.inc}

{ format 6's model rebuilds the spectrum as the frame is read (poaop6.h) }
procedure poa_o6x_frame(m: Pointer; lm, cc, start, en, transient, intra: LongInt); cdecl; external;
procedure poa_o6x_spread(m: Pointer; s: LongInt); cdecl; external;
procedure poa_o6x_coarse(m: Pointer; b, c, q: LongInt); cdecl; external;
procedure poa_o6x_fine(m: Pointer; b, c, q, bits: LongInt); cdecl; external;
procedure poa_o6x_final(m: Pointer; b, c, q, bits: LongInt); cdecl; external;
procedure poa_o6x_at(m: Pointer; s, off: LongInt); cdecl; external;
procedure poa_o6x_leaf(m: Pointer; s, off, n, k, bb, gain: LongInt; y: PLongInt); cdecl; external;
procedure poa_o6x_fwd(m: Pointer; s, n, bb0, rec, td: LongInt); cdecl; external;
procedure poa_o6x_inv(m: Pointer; s, n, bb0, bb, rec, td: LongInt); cdecl; external;
procedure poa_o6x_band(m: Pointer; b, ch, ms: LongInt); cdecl; external;
procedure poa_o6x_put(m: Pointer; b, ch, sign0: LongInt); cdecl; external;
procedure poa_o6x_merge(m: Pointer; b, mid, side, inv, itheta, sign: LongInt); cdecl; external;
procedure poa_o6x_end(m: Pointer; silence: LongInt); cdecl; external;
function poa_op_alloc(e, al: Pointer; ofs, cap: PLongInt; st, en, cc, lm, trim, total: LongInt;
  bits, thresh: PLongInt; out skip: LongInt): LongInt; cdecl; external;
procedure poa_o6_signs(var g: TOpShell; j, info, icdf0, n: LongInt); cdecl; external;
procedure poa_o6_shells(var g: TOpShell; z, p, next: LongInt); cdecl; external;
procedure poa_o6_lap(m: Pointer; fs, decay: LongInt); cdecl; external;
procedure poa_o6_split(m: Pointer; b, stereo, slot, depth, off, n: LongInt); cdecl; external;

const
  BITRES = 3;
  EC_CODE_TOP = LongWord(1) shl 31;
  EC_CODE_BOT = EC_CODE_TOP shr 8;
  EC_CODE_SHIFT = 32 - 8 - 1;
  EC_CODE_EXTRA = 7;
  EC_UINT_BITS = 8;
  LAPLACE_MINP = 1;
  LAPLACE_NMIN = 16;
  QTHETA_OFFSET = 4;
  QTHETA_OFFSET_TWOPHASE = 16;
  FINE_OFFSET = 21;
  MAX_FINE_BITS = 8;
  LOG_MAX_PSEUDO = 6;
  SPREAD_ICDF: array[0..3] of Byte = (25, 23, 2, 0);
  TRIM_ICDF: array[0..10] of Byte = (126, 124, 119, 109, 87, 41, 19, 9, 4, 2, 0);
  TAPSET_ICDF: array[0..2] of Byte = (2, 1, 0);
  SMALL_ENERGY_ICDF: array[0..2] of Byte = (2, 1, 0);
  TF_SELECT: array[0..3, 0..7] of ShortInt = (
    (0, -1, 0, -1, 0, -1, 0, -1),
    (0, -1, 0, -2, 1, 0, 1, -1),
    (0, -2, 0, -3, 2, 0, 1, -1),
    (0, -2, 0, -3, 3, 0, 1, -1));

function ILog(V: LongWord): Integer; inline;
begin
  if V = 0 then Result := 0 else Result := Integer(BsrDWord(V)) + 1;
end;

function IMin(A, B: LongInt): LongInt; inline;
begin if A < B then Result := A else Result := B; end;

function IMax(A, B: LongInt): LongInt; inline;
begin if A > B then Result := A else Result := B; end;

{ ---------------------------------------------------------------- coder }

{$push}{$R-}{$Q-}

procedure TOpHook.StartFrame(Coder: TOpCoder);
begin
end;

procedure TOpHook.ToC(out ar: TArCore; room: SizeInt);
begin
  ar := Default(TArCore);
end;

procedure TOpHook.FromC(const ar: TArCore);
begin
end;

destructor TOpCoder.Destroy;
begin
  Sh.Free;
  inherited Destroy;
end;

procedure TOpCoder.Ctx6(a, b, c, d, e, f: LongInt);
begin
  NCx := 6; Cx[0] := LongWord(a); Cx[1] := LongWord(b); Cx[2] := LongWord(c); Cx[3] := LongWord(d); Cx[4] := LongWord(e); Cx[5] := LongWord(f);
  if Salt <> 0 then for a := 0 to 5 do Cx[a] := Cx[a] xor Salt;
  Nx[0] := 0; Nx[1] := 0; Nx[2] := 0; Nx[3] := 0;
end;

procedure TOpCoder.InitDecode(const Data; Len: Integer);
begin
  if (Len < 0) or (Len > OP_MAX_FRAME) then raise EOpus.Create('frame length');
  Encoding := False;
  if Len > 0 then Move(Data, Buf[0], Len);
  Storage := Len;
  FrameLen := Len;
  EndOffs := 0; EndWindow := 0; NendBits := 0;
  NbitsTotal := 32 + 1 - ((32 - EC_CODE_EXTRA) div 8) * 8;
  Offs := 0;
  Rng := LongWord(1) shl EC_CODE_EXTRA;
  Rem := ReadByte;
  Val := Rng - 1 - LongWord(Rem shr (8 - EC_CODE_EXTRA));
  Err := False;
  DNormalize;
end;

procedure TOpCoder.InitEncode(Len: Integer);
begin
  if (Len < 0) or (Len > OP_MAX_FRAME) then raise EOpus.Create('frame length');
  Encoding := True;
  FillChar(Buf, SizeOf(Buf), 0);
  Storage := Len;
  FrameLen := Len;
  EndOffs := 0; EndWindow := 0; NendBits := 0;
  NbitsTotal := 32 + 1;
  Offs := 0;
  Rng := EC_CODE_TOP;
  Rem := -1;
  Val := 0;
  Ext := 0;
  Err := False;
end;

function TOpCoder.Tell: LongInt;
begin
  Result := NbitsTotal - ILog(Rng);
end;

function TOpCoder.TellFrac: LongWord;
const
  Correction: array[0..7] of LongWord = (35733, 38967, 42495, 46340, 50535, 55109, 60097, 65535);
var
  nbits, r, b: LongWord;
  l: Integer;
begin
  nbits := LongWord(NbitsTotal) shl BITRES;
  l := ILog(Rng);
  r := Rng shr (l - 16);
  b := (r shr 12) - 8;
  if r > Correction[b] then Inc(b);
  l := (l shl 3) + Integer(b);
  Result := nbits - LongWord(l);
end;

function TOpCoder.ReadByte: Integer;
begin
  if Offs < Storage then begin Result := Buf[Offs]; Inc(Offs); end
  else Result := 0;
end;

function TOpCoder.ReadByteFromEnd: Integer;
begin
  if EndOffs < Storage then begin Inc(EndOffs); Result := Buf[Storage - EndOffs]; end
  else Result := 0;
end;

procedure TOpCoder.DNormalize;
var
  sym: LongInt;
begin
  while Rng <= EC_CODE_BOT do
  begin
    if Sh <> nil then
    begin
      Sh.CarryOut(LongInt(Sh.Val shr EC_CODE_SHIFT));
      Sh.Val := (Sh.Val shl 8) and (EC_CODE_TOP - 1);
    end;
    Inc(NbitsTotal, 8);
    Rng := Rng shl 8;
    sym := Rem;
    Rem := ReadByte;
    sym := ((sym shl 8) or Rem) shr (8 - EC_CODE_EXTRA);
    Val := ((Val shl 8) + (255 and not LongWord(sym))) and (EC_CODE_TOP - 1);
  end;
end;

function TOpCoder.DDecode(Ft: LongWord): LongWord;
var
  s: LongWord;
begin
  Ext := Rng div Ft;
  s := Val div Ext;
  if s + 1 < Ft then Result := Ft - (s + 1) else Result := 0;
end;

function TOpCoder.DDecodeBin(B: Integer): LongWord;
var
  s, ft: LongWord;
begin
  Ext := Rng shr B;
  s := Val div Ext;
  ft := LongWord(1) shl B;
  if s + 1 < ft then Result := ft - (s + 1) else Result := 0;
end;

procedure TOpCoder.DUpdate(Fl, Fh, Ft: LongWord);
var
  s: LongWord;
begin
  s := Ext * (Ft - Fh);
  Val := Val - s;
  if (Sh <> nil) and (Fl > 0) then Sh.Val := Sh.Val + Rng - Ext * (Ft - Fl);
  if Fl > 0 then Rng := Ext * (Fh - Fl) else Rng := Rng - s;
  DNormalize;
end;

function TOpCoder.DBits(N: Integer): LongWord;
var
  window: LongWord;
  available: LongInt;
begin
  window := EndWindow;
  available := NendBits;
  if available < N then
    repeat
      window := window or (LongWord(ReadByteFromEnd) shl available);
      Inc(available, 8);
    until available > 32 - 8;
  Result := window and ((LongWord(1) shl N) - 1);
  if N = 32 then Result := window;
  window := window shr N;
  Dec(available, N);
  EndWindow := window;
  NendBits := available;
  Inc(NbitsTotal, N);
  if Sh <> nil then Sh.EBits(Result, N);
end;

function TOpCoder.DUInt(Ft: LongWord): LongWord;
var
  ftb: Integer;
  fq, s, t: LongWord;
begin
  if Ft <= 1 then raise EOpus.Create('uint range');
  Dec(Ft);
  ftb := ILog(Ft);
  if ftb > EC_UINT_BITS then
  begin
    Dec(ftb, EC_UINT_BITS);
    fq := (Ft shr ftb) + 1;
    s := DDecode(fq);
    DUpdate(s, s + 1, fq);
    t := (s shl ftb) or DBits(ftb);
    if t <= Ft then Result := t
    else begin Err := True; Result := Ft; end;
  end
  else
  begin
    Inc(Ft);
    s := DDecode(Ft);
    DUpdate(s, s + 1, Ft);
    Result := s;
  end;
end;

procedure TOpCoder.WriteByte(V: LongWord);
begin
  if Offs + EndOffs >= Storage then begin Err := True; Exit; end;
  Buf[Offs] := Byte(V);
  Inc(Offs);
end;

procedure TOpCoder.WriteByteAtEnd(V: LongWord);
begin
  if Offs + EndOffs >= Storage then begin Err := True; Exit; end;
  Inc(EndOffs);
  Buf[Storage - EndOffs] := Byte(V);
end;

procedure TOpCoder.CarryOut(C: LongInt);
var
  carry: LongInt;
  sym: LongWord;
begin
  if C <> 255 then
  begin
    carry := C shr 8;
    if Rem >= 0 then WriteByte(LongWord(Rem + carry));
    if Ext > 0 then
    begin
      sym := LongWord(255 + carry) and 255;
      repeat
        WriteByte(sym);
        Dec(Ext);
      until Ext = 0;
    end;
    Rem := C and 255;
  end
  else Inc(Ext);
end;

procedure TOpCoder.ENormalize;
begin
  while Rng <= EC_CODE_BOT do
  begin
    CarryOut(LongInt(Val shr EC_CODE_SHIFT));
    Val := (Val shl 8) and (EC_CODE_TOP - 1);
    Rng := Rng shl 8;
    Inc(NbitsTotal, 8);
  end;
end;

procedure TOpCoder.EEncode(Fl, Fh, Ft: LongWord);
var
  r: LongWord;
begin
  r := Rng div Ft;
  if Fl > 0 then
  begin
    Val := Val + Rng - r * (Ft - Fl);
    Rng := r * (Fh - Fl);
  end
  else Rng := Rng - r * (Ft - Fh);
  ENormalize;
end;

procedure TOpCoder.EEncodeBin(Fl, Fh: LongWord; B: Integer);
var
  r: LongWord;
begin
  r := Rng shr B;
  if Fl > 0 then
  begin
    Val := Val + Rng - r * ((LongWord(1) shl B) - Fl);
    Rng := r * (Fh - Fl);
  end
  else Rng := Rng - r * ((LongWord(1) shl B) - Fh);
  ENormalize;
end;

procedure TOpCoder.EBits(V: LongWord; N: Integer);
var
  window: LongWord;
  used: LongInt;
begin
  window := EndWindow;
  used := NendBits;
  if used + N > 32 then
    repeat
      WriteByteAtEnd(window and 255);
      window := window shr 8;
      Dec(used, 8);
    until used < 8;
  window := window or (V shl used);
  Inc(used, N);
  EndWindow := window;
  NendBits := used;
  Inc(NbitsTotal, N);
end;

procedure TOpCoder.EUInt(V, Ft: LongWord);
var
  ftb: Integer;
  fq, fl: LongWord;
begin
  Dec(Ft);
  ftb := ILog(Ft);
  if ftb > EC_UINT_BITS then
  begin
    Dec(ftb, EC_UINT_BITS);
    fq := (Ft shr ftb) + 1;
    fl := V shr ftb;
    EEncode(fl, fl + 1, fq);
    EBits(V and ((LongWord(1) shl ftb) - 1), ftb);
  end
  else EEncode(V, V + 1, Ft + 1);
end;

procedure TOpCoder.Done;
var
  window, msk, en: LongWord;
  used, l: LongInt;
begin
  l := 32 - ILog(Rng);
  msk := (EC_CODE_TOP - 1) shr l;
  en := (Val + msk) and not msk;
  if (en or msk) >= Val + Rng then
  begin
    Inc(l);
    msk := msk shr 1;
    en := (Val + msk) and not msk;
  end;
  while l > 0 do
  begin
    CarryOut(LongInt(en shr EC_CODE_SHIFT));
    en := (en shl 8) and (EC_CODE_TOP - 1);
    Dec(l, 8);
  end;
  if (Rem >= 0) or (Ext > 0) then CarryOut(0);
  window := EndWindow;
  used := NendBits;
  while used >= 8 do
  begin
    WriteByteAtEnd(window and 255);
    window := window shr 8;
    Dec(used, 8);
  end;
  if not Err then
  begin
    if Storage > Offs + EndOffs then
      FillChar(Buf[Offs], Storage - Offs - EndOffs, 0);
    if used > 0 then
    begin
      if EndOffs >= Storage then Err := True
      else
      begin
        l := -l;
        if (Offs + EndOffs >= Storage) and (l < used) then
        begin
          window := window and ((LongWord(1) shl l) - 1);
          Err := True;
        end;
        Buf[Storage - EndOffs - 1] := Buf[Storage - EndOffs - 1] or Byte(window);
      end;
    end;
  end;
end;

{$pop}

procedure TOpCoder.SymHook(El: TOpElem; Band, Info: Integer; Range: LongWord; var V: LongInt);
begin
  if Hook <> nil then begin Hook.Sym(Self, El, Band, Info, Range, V); NCx := 0; end
  else if Encoding then raise EOpus.Create('no symbol source');
  if Encoding and (Range > 0) and ((V < 0) or (LongWord(V) >= Range)) then
    raise EOpus.Create('damaged stream (Opus symbol)');
end;

function TOpCoder.BitLogp(El: TOpElem; Band, Info: Integer; Logp: Integer): Integer;
var
  r, s: LongWord;
  v: LongInt;
begin
  {$push}{$R-}{$Q-}
  if not Encoding then
  begin
    r := Rng;
    s := r shr Logp;
    v := Ord(Val < s);
    if v = 0 then Val := Val - s;
    if (Sh <> nil) and (v <> 0) then Sh.Val := Sh.Val + (r - s);
    if v <> 0 then Rng := s else Rng := r - s;
    DNormalize;
    PdfKind := pkLogp; PdfParam := Logp;
    SymHook(El, Band, Info, 2, v);
  end
  else
  begin
    PdfKind := pkLogp; PdfParam := Logp;
    SymHook(El, Band, Info, 2, v);
    s := Rng shr Logp;
    r := Rng - s;
    if v <> 0 then Val := Val + r;
    if v <> 0 then Rng := s else Rng := r;
    ENormalize;
  end;
  {$pop}
  Result := v;
end;

function TOpCoder.Icdf(El: TOpElem; Band, Info: Integer; const T: array of Byte; Ftb: Integer): Integer;
begin
  Result := IcdfP(El, Band, Info, @T[0], Length(T), Ftb);
end;

function TOpCoder.IcdfP(El: TOpElem; Band, Info: Integer; T: PByte; N, Ftb: Integer): Integer;
var
  r, d, s, tt: LongWord;
  v: LongInt;
begin
  {$push}{$R-}{$Q-}
  if not Encoding then
  begin
    s := Rng;
    d := Val;
    r := s shr Ftb;
    if Known <> nil then
    begin
      v := Known^;
      Inc(Known);
      if v = 0 then tt := s else tt := r * T[v - 1];
      s := r * T[v];
    end
    else
    begin
      v := -1;
      repeat
        tt := s;
        Inc(v);
        s := r * T[v];
      until d >= s;
    end;
    Val := d - s;
    if Sh <> nil then
    begin
      if v > 0 then Sh.Val := Sh.Val + Rng - tt;
      Tape[TapeN] := v;
      Inc(TapeN);
    end;
    Rng := tt - s;
    DNormalize;
    PdfKind := pkIcdf; PdfParam := Ftb; PdfIcdf := T;
    if v >= N then raise EOpus.Create('damaged stream (icdf)');
    SymHook(El, Band, Info, N, v);
  end
  else
  begin
    PdfKind := pkIcdf; PdfParam := Ftb; PdfIcdf := T;
    SymHook(El, Band, Info, N, v);
    r := Rng shr Ftb;
    if v > 0 then
    begin
      Val := Val + Rng - r * T[v - 1];
      Rng := r * (T[v - 1] - T[v]);
    end
    else Rng := Rng - r * T[v];
    ENormalize;
  end;
  {$pop}
  Result := v;
end;

function TOpCoder.UInt(El: TOpElem; Band, Info: Integer; Ft: LongWord): LongWord;
var
  v: LongInt;
begin
  if Ft > LongWord(High(LongInt)) then raise EOpus.Create('uint range');
  PdfKind := pkUniform;
  if not Encoding then
  begin
    v := LongInt(DUInt(Ft));
    SymHook(El, Band, Info, Ft, v);
  end
  else
  begin
    SymHook(El, Band, Info, Ft, v);
    EUInt(LongWord(v), Ft);
  end;
  Result := LongWord(v);
end;

function TOpCoder.Bits(El: TOpElem; Band, Info: Integer; N: Integer): LongWord;
var
  v: LongInt;
begin
  if (N <= 0) or (N > 24) then raise EOpus.Create('raw bits');
  PdfKind := pkUniform;
  if not Encoding then
  begin
    v := LongInt(DBits(N));
    SymHook(El, Band, Info, LongWord(1) shl N, v);
  end
  else
  begin
    SymHook(El, Band, Info, LongWord(1) shl N, v);
    EBits(LongWord(v), N);
  end;
  Result := LongWord(v);
end;

function LaplaceFreq1(Fs0: LongWord; Decay: LongInt): LongWord;
var
  ft: LongWord;
begin
  ft := 32768 - LAPLACE_MINP * (2 * LAPLACE_NMIN) - Fs0;
  Result := LongWord((LongInt(ft) * (16384 - Decay)) shr 15);
end;

function TOpCoder.Laplace(Band, Info: Integer; Fs, Decay: LongWord): LongInt;
var
  v, s, i, di, ndimax: LongInt;
  fl, fm, fs0: LongWord;
begin
  if not Encoding then
  begin
    v := 0;
    fm := DDecodeBin(15);
    fl := 0;
    if fm >= Fs then
    begin
      Inc(v);
      fl := Fs;
      Fs := LaplaceFreq1(Fs, Decay) + LAPLACE_MINP;
      while (Fs > LAPLACE_MINP) and (fm >= fl + 2 * Fs) do
      begin
        Fs := Fs * 2;
        fl := fl + Fs;
        Fs := ((Fs - 2 * LAPLACE_MINP) * Decay) shr 15;
        Fs := Fs + LAPLACE_MINP;
        Inc(v);
      end;
      if Fs <= LAPLACE_MINP then
      begin
        di := (fm - fl) shr 1;
        Inc(v, di);
        fl := fl + LongWord(2 * di * LAPLACE_MINP);
      end;
      if fm < fl + Fs then v := -v
      else fl := fl + Fs;
    end;
    if (fl >= 32768) or (Fs = 0) or (fl > fm) then raise EOpus.Create('laplace');
    { the same interval as the writer's below, for every value of every pdf: Sh needs no other }
    DUpdate(fl, LongWord(IMin(fl + Fs, 32768)), 32768);
    PdfKind := pkUniform;
    SymHook(oeCoarse, Band, Info, 0, v);
    Result := v;
  end
  else
  begin
    SymHook(oeCoarse, Band, Info, 0, v);
    PdfKind := pkUniform;
    if (v > 1000) or (v < -1000) then raise EOpus.Create('damaged stream (Opus energy)');
    Result := v;
    fl := 0;
    if v <> 0 then
    begin
      if v < 0 then s := -1 else s := 0;
      v := (v + s) xor s;
      fl := Fs;
      Fs := LaplaceFreq1(Fs, Decay);
      i := 1;
      while (Fs > 0) and (i < v) do
      begin
        Fs := Fs * 2;
        fl := fl + Fs + 2 * LAPLACE_MINP;
        Fs := (Fs * Decay) shr 15;
        Inc(i);
      end;
      if Fs = 0 then
      begin
        ndimax := (32768 - LongInt(fl) + LAPLACE_MINP - 1) shr 0;
        ndimax := (ndimax - s) shr 1;
        di := IMin(v - i, ndimax - 1);
        if di <> v - i then raise EOpus.Create('damaged stream (Opus energy)');
        fl := fl + LongWord((2 * di + 1 + s) * LAPLACE_MINP);
        fs0 := LongWord(IMin(LAPLACE_MINP, 32768 - LongInt(fl)));
        Fs := fs0;
      end
      else
      begin
        Fs := Fs + LAPLACE_MINP;
        if s = 0 then fl := fl + Fs;
      end;
    end;
    if (fl + Fs > 32768) or (Fs = 0) then raise EOpus.Create('damaged stream (Opus energy)');
    EEncodeBin(fl, fl + Fs, 15);
  end;
end;

function ISqrt32(V: LongWord): LongWord;
var
  b, g, t: LongWord;
  bshift: Integer;
begin
  g := 0;
  bshift := (ILog(V) - 1) shr 1;
  b := LongWord(1) shl bshift;
  repeat
    t := ((g shl 1) + b) shl bshift;
    if t <= V then
    begin
      g := g + b;
      V := V - t;
    end;
    b := b shr 1;
    Dec(bshift);
  until bshift < 0;
  Result := g;
end;

{ Stereo split of more than two coefficients: probability 3 up to qn/2, then 1. }
function TOpCoder.ThetaStep(Band, Info: Integer; Qn: Integer): Integer;
const
  P0 = 3;
var
  x, x0, ft, fs: LongInt;
  fl, fh: LongWord;
begin
  x0 := Qn div 2;
  ft := P0 * (x0 + 1) + x0;
  PdfKind := pkStep; PdfParam := Qn;
  if Encoding then SymHook(oeTheta, Band, Info, LongWord(Qn + 1), x)
  else
  begin
    fs := LongInt(DDecode(LongWord(ft)));
    if fs < (x0 + 1) * P0 then x := fs div P0
    else x := x0 + 1 + (fs - (x0 + 1) * P0);
  end;
  if x <= x0 then begin fl := P0 * x; fh := P0 * (x + 1); end
  else begin fl := (x - 1 - x0) + (x0 + 1) * P0; fh := (x - x0) + (x0 + 1) * P0; end;
  if not Encoding then
  begin
    DUpdate(fl, fh, LongWord(ft));
    SymHook(oeTheta, Band, Info, LongWord(Qn + 1), x);
  end
  else EEncode(fl, fh, LongWord(ft));
  Result := x;
end;

{ Mono split: triangular pdf. }
function TOpCoder.ThetaTri(Band, Info: Integer; Qn: Integer): Integer;
var
  itheta, ft, fm, fs, fl, h: LongInt;
begin
  h := Qn shr 1;
  ft := (h + 1) * (h + 1);
  PdfKind := pkTri; PdfParam := Qn;
  if Encoding then SymHook(oeTheta, Band, Info, LongWord(Qn + 1), itheta)
  else
  begin
    fm := LongInt(DDecode(LongWord(ft)));
    if fm < ((h * (h + 1)) shr 1) then
      itheta := (LongInt(ISqrt32(8 * LongWord(fm) + 1)) - 1) shr 1
    else
      itheta := (2 * (Qn + 1) - LongInt(ISqrt32(8 * LongWord(ft - fm - 1) + 1))) shr 1;
  end;
  if itheta <= h then
  begin
    fs := itheta + 1;
    fl := (itheta * (itheta + 1)) shr 1;
  end
  else
  begin
    fs := Qn + 1 - itheta;
    fl := ft - (((Qn + 1 - itheta) * (Qn + 2 - itheta)) shr 1);
  end;
  if not Encoding then
  begin
    DUpdate(LongWord(fl), LongWord(fl + fs), LongWord(ft));
    SymHook(oeTheta, Band, Info, LongWord(Qn + 1), itheta);
  end
  else EEncode(LongWord(fl), LongWord(fl + fs), LongWord(ft));
  Result := itheta;
end;

{ ---------------------------------------------------------------- PVQ }

{$push}{$R-}{$Q-}
{$pop}

procedure TOpCoder.PulseVec(Band, Depth, N, K: Integer; var Y: array of LongInt);
var
  nc, idx: LongWord;
  j, s: Integer;
begin
  if (N < 2) or (N > OP_MAX_N) or (K <= 0) or (K > 130) then raise EOpus.Create('pulses');
  if not Encoding then
  begin
    nc := poa_op_urow(N, K);
    idx := DUInt(nc);
    if Hook = nil then Exit;      { a check: what they are does not matter }
    poa_op_unrank(N, K, idx, @Y[0]);
    Hook.Pulses(Self, Band, Depth, N, K, Y);
  end
  else
  begin
    if Hook = nil then raise EOpus.Create('no symbol source');
    Hook.Pulses(Self, Band, Depth, N, K, Y);
    s := 0;
    for j := 0 to N - 1 do Inc(s, Abs(Y[j]));
    if s <> K then raise EOpus.Create('damaged stream (Opus pulses)');
    idx := poa_op_rank(N, @Y[0], nc);
    EUInt(idx, nc);
  end;
end;

procedure TOpCoder.ToEc(out E: TOpEc);
begin
  E.Rng := Rng; E.Val := Val; E.Ext := Ext; E.Offs := Offs; E.EndOffs := EndOffs; E.Storage := Storage;
  E.Rem := Rem; E.NbitsTotal := NbitsTotal; E.Err := Ord(Err); E.Enc := Ord(Encoding);
  E.Buf := @Buf[0];
end;

procedure TOpCoder.FromEc(const E: TOpEc);
begin
  Rng := E.Rng; Val := E.Val; Ext := E.Ext; Offs := E.Offs;
  Rem := E.Rem; NbitsTotal := E.NbitsTotal; Err := E.Err <> 0;
end;

procedure TOpCoder.ToShell(var G: TOpShell; Model: Boolean; Room: SizeInt; out E, S: TOpEc; out ar: TArCore);
begin
  ToEc(E);
  G.E := @E; G.S := nil; G.M := nil; G.A := @ar; G.Tape := nil; G.Known := Known;
  if Sh <> nil then
  begin
    Sh.ToEc(S);
    G.S := @S;
    G.Tape := @Tape[TapeN];
  end;
  if Model then
  begin
    G.M := Ox;
    Hook.ToC(ar, Room);
  end;
end;

procedure TOpCoder.FromShell(const G: TOpShell);
begin
  if G.M <> nil then Hook.FromC(G.A^);
  if Sh <> nil then
  begin
    Sh.FromEc(G.S^);
    TapeN := G.Tape - @Tape[0];
  end;
  Known := G.Known;
  FromEc(G.E^);
end;

procedure TOpCoder.Shells(var G: TOpShell; Model: Boolean; const P: array of Integer; Count: Integer);
var
  e, s: TOpEc;
  ar: TArCore;
  i, next: Integer;
begin
  { 15 splits a block of at most 5 decisions, of 12 bits the dearest }
  ToShell(G, Model, 128 * Count, e, s, ar);
  for i := 0 to Count - 1 do
  begin
    if i + 1 < Count then next := P[i + 1] else next := P[i];
    poa_o6_shells(G, 16 * i, P[i], next);
  end;
  FromShell(G);
end;

procedure TOpCoder.Signs(J, Info: Integer; Icdf0: Byte; N: Integer);
var
  g: TOpShell;
  e, s: TOpEc;
  ar: TArCore;
begin
  ToShell(g, Ox <> nil, 64, e, s, ar);
  poa_o6_signs(g, J, Info, Icdf0, N);
  FromShell(g);
end;

procedure CheckStart(C: TOpCoder; const Data; Len, Room: Integer);
begin
  if C.Sh = nil then
  begin
    { at most 12 SILK frames in one (3, of 2 channels, and their LBRR), each
      of 20 blocks of 11 sums, 15 splits, 160 low bits and 16 signs, and
      less than 100 more; CELT's are fewer }
    SetLength(C.Tape, 65536);
    C.Sh := TOpCoder.Create;        { last: with no memory for the tape, there is neither }
  end;
  C.InitDecode(Data, Len);
  C.Sh.InitEncode(Room);          { second: starting to read moves it }
  C.TapeN := 0;
end;

function CheckEnd(C: TOpCoder; const Data; Len: Integer): Boolean;
begin
  C.Sh.Rng := C.Rng;
  C.Sh.Done;
  Result := (not C.Sh.Err) and CompareMem(@C.Sh.Buf[0], @Data, Len);
end;

procedure CeltSetup(C: TOpCoder; Toc: Byte);
begin
  C.LM := OpusCeltLM(Toc);
  if OpusStereo(Toc) then C.Chans := 2 else C.Chans := 1;
  C.StartBand := 0;
  C.EndBand := OpusCeltEnd(Toc);
end;

function CeltRoundTrip(const Data; Len: Integer; Toc: Byte; C: TOpCoder): Boolean;
begin
  Result := False;
  if (Len <= 1) or (Len > OP_MAX_FRAME) or not OpusIsCelt(Toc) then Exit;
  try
    CheckStart(C, Data, Len, Len);
    CeltSetup(C, Toc);
    CeltFrame(C);
    Result := (not C.Err) and (C.Tell <= 8 * Len) and CheckEnd(C, Data, Len);
  except
    on EOutOfMemory do raise;        { an error, and not a frame kept as it is }
    else Result := False;
  end;
end;

function OpusIsCelt(Toc: Byte): Boolean;
begin
  Result := (Toc shr 3) >= 16;
end;

function OpusCeltLM(Toc: Byte): Integer;
begin
  Result := (Toc shr 3) and 3;
end;

function OpusCeltEnd(Toc: Byte): Integer;
begin
  case ((Toc shr 3) - 16) shr 2 of
    0: Result := 13;
    1: Result := 17;
    2: Result := 19;
  else Result := 21;
  end;
end;

function OpusStereo(Toc: Byte): Boolean;
begin
  Result := (Toc and 4) <> 0;
end;

{$push}{$R+}{$Q+}    { these are the file's bytes, and it is not where the time goes }
function OpusFrames(const P: array of Byte; Len: Integer; out F: TOpFrames): Boolean;
var
  pos, rest, i, count, pad, tmp, lastSize: Integer;
  ch: Byte;

  function ParseSize(out S: Integer): Boolean;
  begin
    Result := False;
    if rest < 1 then Exit;
    if P[pos] < 252 then
    begin
      S := P[pos];
      Inc(pos); Dec(rest);
    end
    else
    begin
      if rest < 2 then Exit;
      S := 4 * P[pos + 1] + P[pos];
      Inc(pos, 2); Dec(rest, 2);
    end;
    Result := True;
  end;

begin
  Result := False;
  FillChar(F, SizeOf(F), 0);
  if Len < 1 then Exit;
  F.Toc := P[0];
  pos := 1;
  rest := Len - 1;
  pad := 0;
  case F.Toc and 3 of
    0:
      begin
        count := 1;
        F.Lens[0] := rest;
      end;
    1:
      begin
        count := 2;
        if Odd(rest) then Exit;
        F.Lens[0] := rest div 2;
        F.Lens[1] := rest div 2;
      end;
    2:
      begin
        count := 2;
        if not ParseSize(F.Lens[0]) then Exit;
        if F.Lens[0] > rest then Exit;
        F.Lens[1] := rest - F.Lens[0];
      end;
  else
    begin
      if rest < 1 then Exit;
      ch := P[pos];
      Inc(pos); Dec(rest);
      count := ch and $3F;
      if (count <= 0) or (count > 48) then Exit;
      if (ch and $40) <> 0 then
        repeat
          if rest <= 0 then Exit;
          tmp := P[pos];
          Inc(pos); Dec(rest);
          if tmp = 255 then tmp := 254;
          Dec(rest, tmp);
          Inc(pad, tmp);
        until P[pos - 1] <> 255;
      if rest < 0 then Exit;
      if (ch and $80) <> 0 then
      begin
        lastSize := rest;
        for i := 0 to count - 2 do
        begin
          tmp := rest;
          if not ParseSize(F.Lens[i]) then Exit;
          if F.Lens[i] > rest then Exit;
          lastSize := lastSize - (tmp - rest) - F.Lens[i];
        end;
        if lastSize < 0 then Exit;
        F.Lens[count - 1] := lastSize;
      end
      else
      begin
        if rest mod count <> 0 then Exit;
        for i := 0 to count - 1 do F.Lens[i] := rest div count;
      end;
    end;
  end;
  F.Count := count;
  F.HeadLen := pos;
  F.PadLen := pad;
  for i := 0 to count - 1 do
  begin
    if F.Lens[i] > OP_MAX_FRAME then Exit;
    if i = 0 then F.Offs[0] := pos else F.Offs[i] := F.Offs[i - 1] + F.Lens[i - 1];
  end;
  if F.Offs[count - 1] + F.Lens[count - 1] + pad <> Len then Exit;
  Result := True;
end;
{$pop}

{ ---------------------------------------------------------------- CELT }

var
  { bits2pulses for each size, band and bits (from 257 on, past every cost, the same) }
  PulsesOf: array[0..5 * CELT_NB - 1, 0..257] of Byte;

procedure InitPulsesOf;
var
  t, B, ci, lo, hi, i, mid, clo: Integer;
begin
  for t := 0 to High(PulsesOf) do
    if CELT_CACHE_INDEX[t] >= 0 then
      for B := 0 to 257 do
      begin
        ci := CELT_CACHE_INDEX[t];
        lo := 0;
        hi := CELT_CACHE_BITS[ci];
        for i := 0 to LOG_MAX_PSEUDO - 1 do
        begin
          mid := (lo + hi + 1) shr 1;
          if CELT_CACHE_BITS[ci + mid] >= B - 1 then hi := mid else lo := mid;
        end;
        if lo = 0 then clo := -1 else clo := CELT_CACHE_BITS[ci + lo];
        if B - 1 - clo <= CELT_CACHE_BITS[ci + hi] - (B - 1) then PulsesOf[t, B] := lo else PulsesOf[t, B] := hi;
      end;
end;

function Pulses2Bits(Band, LM, Q: Integer): Integer;
begin
  if Q = 0 then Result := 0
  else Result := CELT_CACHE_BITS[CELT_CACHE_INDEX[(LM + 1) * CELT_NB + Band] + Q] + 1;
end;

function GetPulses(I: Integer): Integer;
begin
  if I < 8 then Result := I else Result := (8 + (I and 7)) shl ((I shr 3) - 1);
end;

function FracMul16(A, B: LongInt): LongInt;
begin
  Result := SarLongint(16384 + LongInt(SmallInt(A)) * LongInt(SmallInt(B)), 15);
end;

function BitexactCos(X: LongInt): LongInt;
var
  tmp, x2: LongInt;
begin
  tmp := (4096 + X * X) shr 13;
  x2 := tmp;
  x2 := (32767 - x2) + FracMul16(x2, (-7651 + FracMul16(x2, (8277 + FracMul16(-626, x2)))));
  Result := 1 + x2;
end;

function BitexactLog2Tan(ISin, ICos: LongInt): LongInt;
var
  lc, ls: Integer;
begin
  lc := ILog(LongWord(ICos));
  ls := ILog(LongWord(ISin));
  ICos := ICos shl (15 - lc);
  ISin := ISin shl (15 - ls);
  Result := (ls - lc) * (1 shl 11)
    + FracMul16(ISin, FracMul16(ISin, -2597) + 7932)
    - FracMul16(ICos, FracMul16(ICos, -2597) + 7932);
end;

const
  EXP2_TABLE8: array[0..7] of LongInt = (16384, 17866, 19483, 21247, 23170, 25267, 27554, 30048);

function ComputeQn(N, B, Offset, PulseCap: Integer; Stereo: Boolean): Integer;
var
  n2, qb: Integer;
begin
  n2 := 2 * N - 1;
  if Stereo and (N = 2) then Dec(n2);
  qb := (B + n2 * Offset) div n2;
  qb := IMin(B - PulseCap - (4 shl BITRES), qb);
  qb := IMin(8 shl BITRES, qb);
  if qb < (1 shl BITRES shr 1) then Result := 1
  else
  begin
    Result := EXP2_TABLE8[qb and 7] shr (14 - (qb shr BITRES));
    Result := ((Result + 1) shr 1) shl 1;
  end;
end;

type
  TBandCtx = record
    C: TOpCoder;
    I: Integer;              { band }
    Intensity: Integer;
    RemainingBits: LongInt;
    AvoidSplitNoise: Boolean;
    Depth: Integer;
    Slot, Off, Gain, Sgn: LongInt;    { the half in hand, for the spectrum }
  end;

  TSplit = record
    Inv, IMid, ISide, Delta, ITheta, QAlloc: LongInt;
  end;

{ Values only matter through the bit counts; the audio is never built. }
procedure ComputeTheta(var Ctx: TBandCtx; out S: TSplit; N: Integer; var B: LongInt;
  B0, LM: Integer; Stereo: Boolean);
var
  qn, pulseCap, offset: Integer;
  itheta, inv, tell: LongInt;
begin
  pulseCap := CELT_LOGN[Ctx.I] + LM * (1 shl BITRES);
  if Stereo and (N = 2) then offset := (pulseCap shr 1) - QTHETA_OFFSET_TWOPHASE
  else offset := (pulseCap shr 1) - QTHETA_OFFSET;
  qn := ComputeQn(N, B, offset, pulseCap, Stereo);
  if Stereo and (Ctx.I >= Ctx.Intensity) then qn := 1;
  itheta := 0;
  inv := 0;
  tell := LongInt(Ctx.C.TellFrac);
  if qn <> 1 then
  begin
    if Ctx.C.Ox <> nil then poa_o6_split(Ctx.C.Ox, Ctx.I, Ord(Stereo), Ctx.Slot, Ctx.Depth, Ctx.Off, N);
    if Stereo and (N > 2) then itheta := Ctx.C.ThetaStep(Ctx.I, Ctx.Depth, qn)
    else if (B0 > 1) or Stereo then itheta := LongInt(Ctx.C.UInt(oeTheta, Ctx.I, Ctx.Depth + 16, LongWord(qn + 1)))
    else itheta := Ctx.C.ThetaTri(Ctx.I, Ctx.Depth, qn);
    itheta := (itheta * 16384) div qn;
  end
  else if Stereo then
  begin
    if (B > 2 shl BITRES) and (Ctx.RemainingBits > 2 shl BITRES) then
      inv := Ctx.C.BitLogp(oeInv, Ctx.I, 0, 2)
    else inv := 0;
    itheta := 0;
  end;
  S.QAlloc := LongInt(Ctx.C.TellFrac) - tell;
  B := B - S.QAlloc;
  if itheta = 0 then
  begin
    S.IMid := 32767; S.ISide := 0; S.Delta := -16384;
  end
  else if itheta = 16384 then
  begin
    S.IMid := 0; S.ISide := 32767; S.Delta := 16384;
  end
  else
  begin
    S.IMid := BitexactCos(itheta);
    S.ISide := BitexactCos(16384 - itheta);
    S.Delta := FracMul16((N - 1) shl 7, BitexactLog2Tan(S.ISide, S.IMid));
  end;
  S.Inv := inv;
  S.ITheta := itheta;
end;

procedure QuantBandN1(var Ctx: TBandCtx; Stereo: Boolean);
var
  c: Integer;
begin
  for c := 0 to Ord(Stereo) do
    if Ctx.RemainingBits >= 1 shl BITRES then
    begin
      Ctx.Sgn := LongInt(Ctx.C.Bits(oeSign1, Ctx.I, c, 1));
      if Ctx.C.Ox <> nil then poa_o6x_put(Ctx.C.Ox, Ctx.I, Ctx.Slot + c, Ctx.Sgn);
      Dec(Ctx.RemainingBits, 1 shl BITRES);
    end;
end;

procedure QuantPartition(var Ctx: TBandCtx; N: Integer; B: LongInt; BB, LM: Integer);
var
  ci, q, currBits, B0: Integer;
  mbits, sbits, delta, itheta, rebalance, g0, off0, gm, gs: LongInt;
  sp: TSplit;
  y: array[0..OP_MAX_N - 1] of LongInt;
begin
  B0 := BB;
  ci := CELT_CACHE_INDEX[(LM + 1) * CELT_NB + Ctx.I];
  if (LM <> -1) and (B > CELT_CACHE_BITS[ci + CELT_CACHE_BITS[ci]] + 12) and (N > 2) then
  begin
    N := N shr 1;
    Dec(LM);
    BB := (BB + 1) shr 1;
    ComputeTheta(Ctx, sp, N, B, B0, LM, False);
    delta := sp.Delta;
    itheta := sp.ITheta;
    if (B0 > 1) and ((itheta and $3FFF) <> 0) then
    begin
      if itheta > 8192 then delta := delta - SarLongint(delta, 4 - LM)
      else delta := IMin(0, delta + ((N shl BITRES) shr (5 - LM)));
    end;
    mbits := IMax(0, IMin(B, (B - delta) div 2));
    sbits := B - mbits;
    Dec(Ctx.RemainingBits, sp.QAlloc);
    rebalance := Ctx.RemainingBits;
    Inc(Ctx.Depth);
    g0 := Ctx.Gain; off0 := Ctx.Off;
    gm := (Int64(g0) * sp.IMid + 16384) shr 15; gs := (Int64(g0) * sp.ISide + 16384) shr 15;
    Ctx.Gain := gm;
    if mbits >= sbits then
    begin
      QuantPartition(Ctx, N, mbits, BB, LM);
      Ctx.Gain := gs; Ctx.Off := off0 + N;
      rebalance := mbits - (rebalance - Ctx.RemainingBits);
      if (rebalance > 3 shl BITRES) and (itheta <> 0) then
        sbits := sbits + rebalance - (3 shl BITRES);
      QuantPartition(Ctx, N, sbits, BB, LM);
    end
    else
    begin
      Ctx.Gain := gs; Ctx.Off := off0 + N;
      QuantPartition(Ctx, N, sbits, BB, LM);
      Ctx.Gain := gm; Ctx.Off := off0;
      rebalance := sbits - (rebalance - Ctx.RemainingBits);
      if (rebalance > 3 shl BITRES) and (itheta <> 16384) then
        mbits := mbits + rebalance - (3 shl BITRES);
      QuantPartition(Ctx, N, mbits, BB, LM);
    end;
    Dec(Ctx.Depth);
    Ctx.Gain := g0; Ctx.Off := off0;
  end
  else
  begin
    q := PulsesOf[(LM + 1) * CELT_NB + Ctx.I, IMax(0, IMin(B, 257))];
    currBits := Pulses2Bits(Ctx.I, LM, q);
    Dec(Ctx.RemainingBits, currBits);
    while (Ctx.RemainingBits < 0) and (q > 0) do
    begin
      Inc(Ctx.RemainingBits, currBits);
      Dec(q);
      currBits := Pulses2Bits(Ctx.I, LM, q);
      Dec(Ctx.RemainingBits, currBits);
    end;
    if q <> 0 then
    begin
      if Ctx.C.Ox <> nil then poa_o6x_at(Ctx.C.Ox, Ctx.Slot, Ctx.Off);
      Ctx.C.PulseVec(Ctx.I, Ctx.Depth, N, GetPulses(q), y);
      if Ctx.C.Ox <> nil then poa_o6x_leaf(Ctx.C.Ox, Ctx.Slot, Ctx.Off, N, GetPulses(q), BB, Ctx.Gain, @y[0]);
    end
    else if Ctx.C.Ox <> nil then poa_o6x_leaf(Ctx.C.Ox, Ctx.Slot, Ctx.Off, N, 0, BB, Ctx.Gain, nil);
  end;
end;

procedure QuantBand(var Ctx: TBandCtx; N: Integer; B: LongInt; BB, LM, TfChange: Integer);
var
  nb, recombine, bb0, td: Integer;
begin
  if N = 1 then begin QuantBandN1(Ctx, False); Exit; end;
  nb := N div BB;
  recombine := 0; bb0 := BB; td := 0;
  if TfChange > 0 then recombine := TfChange;
  BB := BB shr recombine;
  nb := nb shl recombine;
  while ((nb and 1) = 0) and (TfChange < 0) do
  begin
    BB := BB shl 1;
    nb := nb shr 1;
    Inc(TfChange); Inc(td);
  end;
  Ctx.Off := 0;
  if Ctx.C.Ox <> nil then poa_o6x_fwd(Ctx.C.Ox, Ctx.Slot, N, bb0, recombine, td);
  QuantPartition(Ctx, N, B, BB, LM);
  if Ctx.C.Ox <> nil then poa_o6x_inv(Ctx.C.Ox, Ctx.Slot, N, bb0, BB, recombine, td);
end;

procedure QuantBandStereo(var Ctx: TBandCtx; N: Integer; B: LongInt; BB, LM, TfChange: Integer);
var
  sp: TSplit;
  mbits, sbits, rebalance, sgn: LongInt;
begin
  Ctx.Slot := 0;
  if N = 1 then begin QuantBandN1(Ctx, True); Exit; end;
  if Ctx.C.Ox <> nil then poa_o6x_band(Ctx.C.Ox, Ctx.I, 0, 1);
  sgn := 0;
  ComputeTheta(Ctx, sp, N, B, BB, LM, True);
  if N = 2 then
  begin
    mbits := B;
    sbits := 0;
    if (sp.ITheta <> 0) and (sp.ITheta <> 16384) then sbits := 1 shl BITRES;
    mbits := mbits - sbits;
    Dec(Ctx.RemainingBits, sp.QAlloc + sbits);
    if sbits <> 0 then sgn := LongInt(Ctx.C.Bits(oeSideSign, Ctx.I, 0, 1));
    Ctx.Gain := 32768;
    QuantBand(Ctx, N, mbits, BB, LM, TfChange);
  end
  else
  begin
    mbits := IMax(0, IMin(B, (B - sp.Delta) div 2));
    sbits := B - mbits;
    Dec(Ctx.RemainingBits, sp.QAlloc);
    rebalance := Ctx.RemainingBits;
    if mbits >= sbits then
    begin
      Ctx.Depth := 0; Ctx.Slot := 0; Ctx.Gain := 32768;
      QuantBand(Ctx, N, mbits, BB, LM, TfChange);
      rebalance := mbits - (rebalance - Ctx.RemainingBits);
      if (rebalance > 3 shl BITRES) and (sp.ITheta <> 0) then
        sbits := sbits + rebalance - (3 shl BITRES);
      Ctx.Depth := 8; Ctx.Slot := 1; Ctx.Gain := sp.ISide;
      QuantBand(Ctx, N, sbits, BB, LM, TfChange);
    end
    else
    begin
      Ctx.Depth := 8; Ctx.Slot := 1; Ctx.Gain := sp.ISide;
      QuantBand(Ctx, N, sbits, BB, LM, TfChange);
      rebalance := sbits - (rebalance - Ctx.RemainingBits);
      if (rebalance > 3 shl BITRES) and (sp.ITheta <> 16384) then
        mbits := mbits + rebalance - (3 shl BITRES);
      Ctx.Depth := 0; Ctx.Slot := 0; Ctx.Gain := 32768;
      QuantBand(Ctx, N, mbits, BB, LM, TfChange);
    end;
    Ctx.Depth := 0; Ctx.Slot := 0;
  end;
  if Ctx.C.Ox <> nil then poa_o6x_merge(Ctx.C.Ox, Ctx.I, sp.IMid, sp.ISide, sp.Inv, sp.ITheta, sgn);
end;

procedure QuantAllBands(C: TOpCoder; Start, EndB: Integer; const Pulses: array of LongInt;
  ShortBlocks: Boolean; DualStereo: Boolean; Intensity: Integer; const TfRes: array of Integer;
  TotalBits, Balance: LongInt; LM, CodedBands: Integer);
var
  ctx: TBandCtx;
  i, N, M, BB, b: LongInt;
  tell, currBalance: LongInt;
  stereo: Boolean;
begin
  M := 1 shl LM;
  if ShortBlocks then BB := M else BB := 1;
  stereo := C.Chans = 2;
  ctx.C := C;
  ctx.Intensity := Intensity;
  ctx.AvoidSplitNoise := BB > 1;
  ctx.Depth := 0;
  for i := Start to EndB - 1 do
  begin
    ctx.I := i;
    N := M * CELT_EBANDS[i + 1] - M * CELT_EBANDS[i];
    tell := LongInt(C.TellFrac);
    if i <> Start then Balance := Balance - tell;
    ctx.RemainingBits := TotalBits - tell - 1;
    if i <= CodedBands - 1 then
    begin
      currBalance := Balance div IMin(3, CodedBands - i);
      b := IMax(0, IMin(16383, IMin(ctx.RemainingBits + 1, Pulses[i] + currBalance)));
    end
    else b := 0;
    if DualStereo and (i = Intensity) then DualStereo := False;
    ctx.Depth := 0;
    ctx.Gain := 32768; ctx.Off := 0; ctx.Slot := 0;
    if DualStereo then
    begin
      if C.Ox <> nil then poa_o6x_band(C.Ox, i, 0, 0);
      QuantBand(ctx, N, b div 2, BB, LM, TfRes[i]);
      if (C.Ox <> nil) and (N > 1) then begin poa_o6x_put(C.Ox, i, 0, 0); poa_o6x_band(C.Ox, i, 1, 0); end;
      ctx.Depth := 8;
      if N = 1 then ctx.Slot := 1;
      QuantBand(ctx, N, b div 2, BB, LM, TfRes[i]);
      if (C.Ox <> nil) and (N > 1) then poa_o6x_put(C.Ox, i, 1, 0);
      ctx.Depth := 0; ctx.Slot := 0;
    end
    else if stereo then QuantBandStereo(ctx, N, b, BB, LM, TfRes[i])
    else
    begin
      if C.Ox <> nil then poa_o6x_band(C.Ox, i, 0, 0);
      QuantBand(ctx, N, b, BB, LM, TfRes[i]);
      if (C.Ox <> nil) and (N > 1) then poa_o6x_put(C.Ox, i, 0, 0);
    end;
    Balance := Balance + Pulses[i] + tell;
    ctx.AvoidSplitNoise := False;
  end;
end;

function ComputeAllocation(C: TOpCoder; Start, EndB: Integer; const Offsets, Cap: array of LongInt;
  AllocTrim: Integer; out Intensity: Integer; out DualStereo: Boolean; Total: LongInt;
  out Balance: LongInt; var Bits, EBits: array of LongInt; var FinePriority: array of Integer;
  CC, LM: Integer): Integer;
var
  j, N, codedBands, skipStart, skipRsv, intensityRsv, dualRsv: LongInt;
  thresh: array[0..CELT_NB - 1] of LongInt;
  psum, tmp, allocFloor, logM, left, percoeff, bandWidth,
    bandBits, rem, N0, den, offset, NClogN, excess, bit, extraFine, extraBits: LongInt;
  stereo, dual: Boolean;
begin
  Total := IMax(Total, 0);
  skipStart := Start;
  if Total >= 1 shl BITRES then skipRsv := 1 shl BITRES else skipRsv := 0;
  Total := Total - skipRsv;
  intensityRsv := 0;
  dualRsv := 0;
  if CC = 2 then
  begin
    intensityRsv := CELT_LOG2_FRAC[EndB - Start];
    if intensityRsv > Total then intensityRsv := 0
    else
    begin
      Total := Total - intensityRsv;
      if Total >= 1 shl BITRES then dualRsv := 1 shl BITRES else dualRsv := 0;
      Total := Total - dualRsv;
    end;
  end;
  psum := poa_op_alloc(@CELT_EBANDS[0], @CELT_ALLOC[0], @Offsets[0], @Cap[0], Start, EndB, CC, LM,
    AllocTrim, Total, @Bits[0], @thresh[0], skipStart);
  allocFloor := CC shl BITRES;
  stereo := CC > 1;
  logM := LM shl BITRES;
  codedBands := EndB;
  while True do
  begin
    j := codedBands - 1;
    if j <= skipStart then
    begin
      Total := Total + skipRsv;
      Break;
    end;
    left := Total - psum;
    percoeff := left div (CELT_EBANDS[codedBands] - CELT_EBANDS[Start]);
    left := left - (CELT_EBANDS[codedBands] - CELT_EBANDS[Start]) * percoeff;
    rem := IMax(left - (CELT_EBANDS[j] - CELT_EBANDS[Start]), 0);
    bandWidth := CELT_EBANDS[codedBands] - CELT_EBANDS[j];
    bandBits := Bits[j] + percoeff * bandWidth + rem;
    if bandBits >= IMax(thresh[j], allocFloor + (1 shl BITRES)) then
    begin
      if C.BitLogp(oeSkip, j, 0, 1) <> 0 then Break;
      psum := psum + (1 shl BITRES);
      bandBits := bandBits - (1 shl BITRES);
    end;
    psum := psum - (Bits[j] + intensityRsv);
    if intensityRsv > 0 then intensityRsv := CELT_LOG2_FRAC[j - Start];
    psum := psum + intensityRsv;
    if bandBits >= allocFloor then
    begin
      psum := psum + allocFloor;
      Bits[j] := allocFloor;
    end
    else Bits[j] := 0;
    Dec(codedBands);
  end;
  if intensityRsv > 0 then
    Intensity := Start + LongInt(C.UInt(oeIntensity, -1, 0, LongWord(codedBands + 1 - Start)))
  else Intensity := 0;
  if Intensity <= Start then
  begin
    Total := Total + dualRsv;
    dualRsv := 0;
  end;
  if dualRsv > 0 then dual := C.BitLogp(oeDual, -1, 0, 1) <> 0
  else dual := False;
  DualStereo := dual;
  left := Total - psum;
  percoeff := left div (CELT_EBANDS[codedBands] - CELT_EBANDS[Start]);
  left := left - (CELT_EBANDS[codedBands] - CELT_EBANDS[Start]) * percoeff;
  for j := Start to codedBands - 1 do
    Bits[j] := Bits[j] + percoeff * (CELT_EBANDS[j + 1] - CELT_EBANDS[j]);
  for j := Start to codedBands - 1 do
  begin
    tmp := IMin(left, CELT_EBANDS[j + 1] - CELT_EBANDS[j]);
    Bits[j] := Bits[j] + tmp;
    left := left - tmp;
  end;
  Balance := 0;
  j := Start;
  while j < codedBands do
  begin
    N0 := CELT_EBANDS[j + 1] - CELT_EBANDS[j];
    N := N0 shl LM;
    bit := Bits[j] + Balance;
    if N > 1 then
    begin
      excess := IMax(bit - Cap[j], 0);
      Bits[j] := bit - excess;
      den := CC * N;
      if (CC = 2) and (N > 2) and not dual and (j < Intensity) then Inc(den);
      NClogN := den * (CELT_LOGN[j] + logM);
      offset := (NClogN shr 1) - den * FINE_OFFSET;
      if N = 2 then offset := offset + ((den shl BITRES) shr 2);
      if Bits[j] + offset < (den * 2) shl BITRES then offset := offset + (NClogN shr 2)
      else if Bits[j] + offset < (den * 3) shl BITRES then offset := offset + (NClogN shr 3);
      EBits[j] := IMax(0, Bits[j] + offset + (den shl (BITRES - 1)));
      EBits[j] := (EBits[j] div den) shr BITRES;
      if CC * EBits[j] > (Bits[j] shr BITRES) then
        EBits[j] := (Bits[j] shr Ord(stereo)) shr BITRES;
      EBits[j] := IMin(EBits[j], MAX_FINE_BITS);
      FinePriority[j] := Ord(EBits[j] * (den shl BITRES) >= Bits[j] + offset);
      Bits[j] := Bits[j] - ((CC * EBits[j]) shl BITRES);
    end
    else
    begin
      excess := IMax(0, bit - (CC shl BITRES));
      Bits[j] := bit - excess;
      EBits[j] := 0;
      FinePriority[j] := 1;
    end;
    if excess > 0 then
    begin
      extraFine := IMin(excess shr (Ord(stereo) + BITRES), MAX_FINE_BITS - EBits[j]);
      EBits[j] := EBits[j] + extraFine;
      extraBits := (extraFine * CC) shl BITRES;
      FinePriority[j] := Ord(extraBits >= excess - Balance);
      excess := excess - extraBits;
    end;
    Balance := excess;
    Inc(j);
  end;
  while j < EndB do
  begin
    EBits[j] := (Bits[j] shr Ord(stereo)) shr BITRES;
    Bits[j] := 0;
    FinePriority[j] := Ord(EBits[j] < 1);
    Inc(j);
  end;
  Result := codedBands;
end;

procedure CeltFrame(C: TOpCoder);
var
  LM, M, CC, start, endB, i, ch, tell, totalBits, len: LongInt;
  silence, isTransient, intra: Boolean;
  budget, pi, qi, logp, tfSelectRsv, tfChanged, curr, tfSelect: LongInt;
  tfRes: array[0..CELT_NB - 1] of Integer;
  cap, offsets, pulses, fineQuant: array[0..CELT_NB - 1] of LongInt;
  finePriority: array[0..CELT_NB - 1] of Integer;
  width, quanta, dynallocLogp, loopLogp, boost, allocTrim, bits, antiRsv,
    codedBands, intensity, balance, prio, bitsLeft, octave, v: LongInt;
  dual: Boolean;
begin
  LM := C.LM;
  CC := C.Chans;
  start := C.StartBand;
  endB := C.EndBand;
  M := 1 shl LM;
  len := C.Storage;
  totalBits := len * 8;
  tell := C.Tell;
  if tell >= totalBits then silence := True
  else if tell = 1 then silence := C.BitLogp(oeSilence, -1, 0, 15) <> 0
  else silence := False;
  if silence then
  begin
    tell := len * 8;
    C.NbitsTotal := C.NbitsTotal + tell - C.Tell;
  end;
  if (start = 0) and (tell + 16 <= totalBits) then
  begin
    if C.BitLogp(oePfOn, -1, 0, 1) <> 0 then
    begin
      octave := LongInt(C.UInt(oePfOctave, -1, 0, 6));
      C.Bits(oePfPeriod, -1, octave, 4 + octave);
      C.Bits(oePfGain, -1, 0, 3);
      if C.Tell + 2 <= totalBits then C.Icdf(oePfTapset, -1, 0, TAPSET_ICDF, 2);
    end;
    tell := C.Tell;
  end;
  isTransient := False;
  if (LM > 0) and (tell + 3 <= totalBits) then
  begin
    isTransient := C.BitLogp(oeTransient, -1, 0, 3) <> 0;
    tell := C.Tell;
  end;
  intra := False;
  if tell + 3 <= totalBits then intra := C.BitLogp(oeIntra, -1, 0, 3) <> 0;
  if C.Ox <> nil then
  begin
    poa_o6x_frame(C.Ox, LM, CC, start, endB, Ord(isTransient), Ord(intra));
    poa_o6x_spread(C.Ox, 0);
  end;

  { coarse energy }
  budget := LongInt(C.Storage) * 8;
  for i := start to endB - 1 do
    for ch := 0 to CC - 1 do
    begin
      tell := C.Tell;
      if budget - tell >= 15 then
      begin
        pi := 2 * IMin(i, 20);
        if C.Ox <> nil then poa_o6_lap(C.Ox, LongInt(CELT_E_PROB[(LM * 2 + Ord(intra)) * 42 + pi]) shl 7, LongInt(CELT_E_PROB[(LM * 2 + Ord(intra)) * 42 + pi + 1]) shl 6);
        v := C.Laplace(i, ch, LongWord(CELT_E_PROB[(LM * 2 + Ord(intra)) * 42 + pi]) shl 7,
          LongWord(CELT_E_PROB[(LM * 2 + Ord(intra)) * 42 + pi + 1]) shl 6);
      end
      else if budget - tell >= 2 then
      begin
        v := C.Icdf(oeCoarseSmall, i, ch, SMALL_ENERGY_ICDF, 2);
        v := (v shr 1) xor -(v and 1);
      end
      else if budget - tell >= 1 then v := -C.BitLogp(oeCoarseBit, i, ch, 1)
      else v := -1;
      if C.Ox <> nil then poa_o6x_coarse(C.Ox, i, ch, v);
    end;

  { tf }
  budget := LongInt(C.Storage) * 8;
  tell := C.Tell;
  if isTransient then logp := 2 else logp := 4;
  tfSelectRsv := Ord((LM > 0) and (tell + logp + 1 <= budget));
  budget := budget - tfSelectRsv;
  tfChanged := 0;
  curr := 0;
  for i := start to endB - 1 do
  begin
    if tell + logp <= budget then
    begin
      curr := curr xor C.BitLogp(oeTf, i, Ord(isTransient), logp);
      tell := C.Tell;
      tfChanged := tfChanged or curr;
    end;
    tfRes[i] := curr;
    if isTransient then logp := 4 else logp := 5;
  end;
  tfSelect := 0;
  if (tfSelectRsv <> 0) and
    (TF_SELECT[LM, 4 * Ord(isTransient) + 0 + tfChanged] <>
     TF_SELECT[LM, 4 * Ord(isTransient) + 2 + tfChanged]) then
    tfSelect := C.BitLogp(oeTfSelect, -1, 0, 1);
  for i := start to endB - 1 do
    tfRes[i] := TF_SELECT[LM, 4 * Ord(isTransient) + 2 * tfSelect + tfRes[i]];

  tell := C.Tell;
  if tell + 4 <= totalBits then
  begin
    v := C.Icdf(oeSpread, -1, 0, SPREAD_ICDF, 5);
    if C.Ox <> nil then poa_o6x_spread(C.Ox, v);
  end
  else if C.Ox <> nil then poa_o6x_spread(C.Ox, 2);

  for i := 0 to CELT_NB - 1 do
    cap[i] := ((CELT_CACHE_CAPS[CELT_NB * (2 * LM + CC - 1) + i] + 64) * CC *
      ((CELT_EBANDS[i + 1] - CELT_EBANDS[i]) shl LM)) shr 2;

  dynallocLogp := 6;
  totalBits := totalBits shl BITRES;
  tell := LongInt(C.TellFrac);
  for i := start to endB - 1 do
  begin
    width := (CC * (CELT_EBANDS[i + 1] - CELT_EBANDS[i])) shl LM;
    quanta := IMin(width shl BITRES, IMax(6 shl BITRES, width));
    loopLogp := dynallocLogp;
    boost := 0;
    while (tell + (loopLogp shl BITRES) < totalBits) and (boost < cap[i]) do
    begin
      if C.BitLogp(oeDynalloc, i, Ord(loopLogp = 1), loopLogp) = 0 then
      begin
        tell := LongInt(C.TellFrac);
        Break;
      end;
      tell := LongInt(C.TellFrac);
      boost := boost + quanta;
      totalBits := totalBits - quanta;
      loopLogp := 1;
    end;
    offsets[i] := boost;
    if boost > 0 then dynallocLogp := IMax(2, dynallocLogp - 1);
  end;
  if tell + (6 shl BITRES) <= totalBits then allocTrim := C.Icdf(oeTrim, -1, 0, TRIM_ICDF, 7)
  else allocTrim := 5;
  bits := ((len * 8) shl BITRES) - LongInt(C.TellFrac) - 1;
  if isTransient and (LM >= 2) and (bits >= (LM + 2) shl BITRES) then antiRsv := 1 shl BITRES
  else antiRsv := 0;
  bits := bits - antiRsv;
  codedBands := ComputeAllocation(C, start, endB, offsets, cap, allocTrim, intensity, dual,
    bits, balance, pulses, fineQuant, finePriority, CC, LM);

  { fine energy }
  for i := start to endB - 1 do
    if fineQuant[i] > 0 then
      for ch := 0 to CC - 1 do
      begin
        v := LongInt(C.Bits(oeFine, i, ch + 2 * fineQuant[i], fineQuant[i]));
        if C.Ox <> nil then poa_o6x_fine(C.Ox, i, ch, v, fineQuant[i]);
      end;

  QuantAllBands(C, start, endB, pulses, isTransient, dual, intensity, tfRes,
    len * (8 shl BITRES) - antiRsv, balance, LM, codedBands);

  if antiRsv > 0 then C.Bits(oeAntiCollapse, -1, 0, 1);

  bitsLeft := len * 8 - C.Tell;
  for prio := 0 to 1 do
  begin
    i := start;
    while (i < endB) and (bitsLeft >= CC) do
    begin
      if (fineQuant[i] < MAX_FINE_BITS) and (finePriority[i] = prio) then
        for ch := 0 to CC - 1 do
        begin
          v := LongInt(C.Bits(oeFinal, i, ch, 1));
          if C.Ox <> nil then poa_o6x_final(C.Ox, i, ch, v, fineQuant[i]);
          Dec(bitsLeft);
        end;
      Inc(i);
    end;
  end;
  if C.Ox <> nil then poa_o6x_end(C.Ox, Ord(silence));
end;

initialization
  InitPulsesOf;
  if HaveCpu then poa_op_uinit;
end.
