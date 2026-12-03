--- Fig tactical / regression suite.
--
-- Every position here was composed by hand for this project (no positions are
-- taken from published test suites). Positions are written as piece lists:
--   w / b   space-separated pieces, letter + square, e.g. "Kg1 Rd1 Pf2"
--   stm     side to move, "w" or "b"
--   bm      list of solution moves in SAN (any of them counts as solved)
--   theme   short description; the id prefix gives the category:
--           M1..M4 mate in N, F fork, P pin/skewer, D discovered attack,
--           R removing the defender, S sacrifice, PR promotion, E endgame
--   flip    instead of a position, the id of another entry: the colour-mirrored
--           twin of that entry (ranks reflected, colours swapped, side to move
--           swapped, solutions mirrored). Twins test the black side of every
--           code path and the colour symmetry of the search.
-- No castling rights and no en passant square are set.
--
-- tools/tactics.lua runs the suite at a fixed time per position; with
-- --verify it searches each position deeply and scores every root move, to
-- check that the listed solutions are the only clearly best moves.

return {
  -- mate in 1 -------------------------------------------------------------
  { id = "M1-01", theme = "back-rank mate", stm = "w", w = "Kg1 Rd1 Pf2 Pg2 Ph2", b = "Kg8 Pf7 Pg7 Ph7", bm = { "Rd8#" } },
  { id = "M1-02", theme = "queen and king, edge mate", stm = "w", w = "Kg6 Qb1", b = "Kh8", bm = { "Qb8#" } },
  { id = "M1-03", theme = "smothered mate", stm = "w", w = "Kg1 Ng5 Pa2", b = "Kh8 Rg8 Pg7 Ph7", bm = { "Nf7#" } },
  { id = "M1-04", theme = "long-diagonal battery", stm = "w", w = "Kg1 Qd4 Bb2 Pf2 Pg2 Ph2", b = "Kg8 Ra8 Rf8 Pa7 Pf7 Pg6 Ph7", bm = { "Qh8#", "Qg7#" } },
  { id = "M1-05", theme = "back-rank mate, black", stm = "b", w = "Kg1 Qa4 Pf2 Pg2 Ph2", b = "Kg8 Re8 Pf7 Pg7 Ph7", bm = { "Re1#" } },
  { id = "M1-06", theme = "rook and king, edge mate", stm = "w", w = "Kg6 Ra1", b = "Kh8", bm = { "Ra8#" } },
  { id = "M1-07", theme = "queen-bishop battery on h7", stm = "w", w = "Kg1 Qd3 Bb1 Pf2 Pg2 Ph2", b = "Kg8 Rf8 Pa7 Pb7 Pf7 Pg7 Ph6", bm = { "Qh7#" } },
  { id = "M1-08", theme = "rook and bishop on the d-file (Opera pattern)", stm = "w", w = "Kc1 Rd1 Bg5 Pa2 Pb2 Pc2", b = "Ke8 Bf8 Pa7 Pb7 Pe6 Pf7", bm = { "Rd8#" } },
  { id = "M1-09", theme = "queen and knight on f7", stm = "w", w = "Kg1 Qh5 Ne5 Pf2 Pg2 Ph2", b = "Ke8 Qd8 Ra8 Rh8 Bf8 Pd7 Pe7 Pf7 Pg7 Ph7", bm = { "Qxf7#" } },
  { id = "M1-10", theme = "queen-bishop battery on g2, black", stm = "b", w = "Kh1 Rf1 Pf2 Pg2 Ph2", b = "Kg8 Qc6 Bb7 Pf7 Pg7 Ph7", bm = { "Qxg2#" } },
  { id = "M1-11", theme = "rook and knight (Arabian pattern)", stm = "w", w = "Kg1 Rb7 Nf6", b = "Kh8 Pa7", bm = { "Rh7#" } },
  { id = "M1-12", theme = "smothered mate, black", stm = "b", w = "Kh1 Rg1 Pg2 Ph2", b = "Kg8 Ne4", bm = { "Nf2#" } },
  { id = "M1-13", theme = "pawn mate (gxh7 would stalemate)", stm = "w", w = "Kf7 Pg6", b = "Kh8 Ph7", bm = { "g7#" } },
  { id = "M1-14", theme = "KQK: mate, not stalemate (Qc2?)", stm = "w", w = "Kb3 Qc4", b = "Ka1", bm = { "Qc1#", "Qf1#" } },
  { id = "M1-15", theme = "two bishops", stm = "w", w = "Kg6 Bc4 Bf8", b = "Kh8", bm = { "Bg7#" } },
  { id = "M1-16", theme = "KQK corner", stm = "w", w = "Kb6 Qh2", b = "Ka8", bm = { "Qh8#" } },
  { id = "M1-17", theme = "rook and bishop (Morphy pattern)", stm = "w", w = "Kc1 Rg1 Bd6", b = "Kh8 Ph7", bm = { "Be5#" } },
  { id = "M1-18", theme = "queen on h7 supported by a pawn", stm = "w", w = "Kg1 Qh3 Pg6", b = "Kg8 Rf8 Pa7 Pf7", bm = { "Qh7#" } },
  { id = "M1-19", theme = "epaulette mate", stm = "w", w = "Kg1 Qa2", b = "Ke8 Rd8 Rf8 Pa7 Pb7 Pg7 Ph7", bm = { "Qe6#" } },
  { id = "M1-20", theme = "queen-bishop battery on h2, black", stm = "b", w = "Kh1 Rf1 Pf2 Pg2 Ph2", b = "Kg8 Qe5 Bd6 Pf7 Pg7 Ph7", bm = { "Qxh2#" } },
  { id = "M1-21", theme = "queen and knight on g7", stm = "w", w = "Kg1 Qd4 Nf5 Pa2 Pb2 Pf2 Pg2 Ph2", b = "Kg8 Rf8 Pa7 Pb7 Pf7 Ph7", bm = { "Qg7#", "Ne7#", "Nh6#" } },
  { id = "M1-22", theme = "rook and bishop on the back rank", stm = "w", w = "Kg1 Re1 Bh5 Pa2", b = "Kg8 Pa7 Pg7 Ph7", bm = { "Re8#" } },
  { id = "M1-23", theme = "queen and king, g7", stm = "w", w = "Kh6 Qa1", b = "Kg8", bm = { "Qg7#" } },
  { id = "M1-24", theme = "queenside back rank", stm = "w", w = "Kg1 Rc1", b = "Ka8 Pa7 Pb7", bm = { "Rc8#" } },
  { id = "M1-25", theme = "queen and rook on the h-file", stm = "w", w = "Kg1 Qh6 Rh3", b = "Kg8 Rf8 Pf7 Pg6", bm = { "Qh8#", "Qh7#" } },
  { id = "M1-27", theme = "bishop and knight in the corner", stm = "w", w = "Kf7 Ng5 Bf4", b = "Kh8", bm = { "Be5#" } },
  { id = "M1-26", theme = "queen and bishop take g7", stm = "w", w = "Kg1 Qg4 Bb2 Pf2 Pg2 Ph2", b = "Kg8 Rf8 Pf7 Pg7 Ph7", bm = { "Qxg7#" } },

  -- mate in 2, 3, 4 ---------------------------------------------------------
  { id = "M2-01", theme = "queen sacrifice, back rank", stm = "w", w = "Kg1 Qe2 Re1 Pf2 Pg2 Ph2", b = "Kg8 Qd8 Re8 Pf7 Pg7 Ph7", bm = { "Qxe8+" } },
  { id = "M2-02", theme = "queen sacrifice, smothered mate", stm = "w", w = "Kg1 Qd5 Nh6 Pa2 Pb2 Pg2 Ph2", b = "Kh8 Re8 Pa7 Pb7 Pg7 Ph7", bm = { "Qg8+" } },
  { id = "M2-03", theme = "queen sacrifice, two bishops (Boden pattern)", stm = "w", w = "Kg1 Qf3 Bf4 Bf1 Pa2 Pb2 Pc2 Pf2 Pg2 Ph2", b = "Kc8 Rd8 Nd7 Nc6 Pa7 Pb7 Pf7 Pg7 Ph7", bm = { "Qxc6+" } },
  { id = "M2-04", theme = "deflection on e8", stm = "w", w = "Kg1 Qd7 Re1 Pf2 Pg2 Ph2", b = "Kg8 Ra8 Pa7 Pf7 Pg7 Ph7", bm = { "Re8+", "Qe8+" } },
  { id = "M2-05", theme = "queen and pawn on f7", stm = "w", w = "Kg1 Qh5 Pg6 Pa2 Pb2", b = "Kg8 Re8 Pa7 Pb7", bm = { "Qh7+" } },
  { id = "M2-06", theme = "quiet queen move, unstoppable Qg7#", stm = "w", w = "Kg1 Qd2 Rf1 Pf6 Pa2 Pb2 Pg2 Ph2", b = "Kg8 Qa4 Rf8 Pa7 Pb7 Pf7 Pg6 Ph7", bm = { "Qh6" } },
  { id = "M2-07", theme = "doubled rooks, back rank, black", stm = "b", w = "Kg1 Qc2 Rd1 Pa2 Pb2 Pf2 Pg2 Ph2", b = "Kg8 Rd8 Rd7 Pa7 Pb7 Pf7 Pg7 Ph7", bm = { "Rxd1+" } },
  { id = "M2-08", theme = "rook sacrifice on the back rank, queen behind", stm = "w", w = "Kg1 Qd1 Rd2 Pf2 Pg2 Ph2", b = "Kg8 Rc8 Pa7 Pf7 Pg7 Ph7", bm = { "Rd8+" } },
  { id = "M2-09", theme = "KRK mate in two", stm = "w", w = "Kf6 Rd1", b = "Kh8", bm = { "Kg6", "Kf7" } },
  { id = "M3-01", theme = "knight check, queen sacrifice, rook mate (Anastasia pattern)", stm = "w", w = "Kg1 Qh5 Nd5 Rd3 Pa2 Pb2 Pf2 Pg2 Ph2", b = "Kg8 Ra8 Rf8 Pa7 Pb7 Pf7 Pg7 Ph7", bm = { "Ne7+" } },
  { id = "M4-01", theme = "smothered mate in four", stm = "w", w = "Kg1 Qc4 Ne5 Pa2 Pb2 Pg2 Ph2", b = "Kh8 Re8 Pa7 Pb7 Pg7 Ph7", bm = { "Nf7+" } },

  -- forks -----------------------------------------------------------------
  { id = "F-01", theme = "knight forks king and queen", stm = "w", w = "Kg1 Qd1 Ra1 Nd5 Pa2 Pb2 Pf2 Pg2 Ph2", b = "Kg8 Qc8 Ra8 Be6 Pa7 Pb7 Pf7 Pg7 Ph7", bm = { "Ne7+" } },
  { id = "F-02", theme = "knight forks king and rook", stm = "w", w = "Kg1 Rc1 Rd1 Nb5 Be2 Pa2 Pb2 Pf2 Pg2 Ph2", b = "Ke8 Ra8 Rh8 Bg6 Nf6 Pa7 Pb6 Pe6 Pf7 Pg7 Ph7", bm = { "Nc7+" } },
  { id = "F-03", theme = "pawn forks knight and bishop", stm = "w", w = "Kg1 Qd1 Ra1 Rf1 Nf3 Bc1 Pa2 Pb2 Pc2 Pd4 Pe4 Pf2 Pg2 Ph2", b = "Kg8 Qc7 Ra8 Rf8 Nc6 Be6 Pa7 Pb7 Pd6 Pf7 Pg7 Ph7", bm = { "d5" } },
  { id = "F-04", theme = "queen check forks king and rook", stm = "w", w = "Kg1 Qd1 Rf1 Bc1 Nc3 Pa2 Pb2 Pc2 Pf2 Pg2 Ph2", b = "Kg8 Qe7 Ra8 Bb6 Nh5 Pa6 Pf6 Pg7 Ph7", bm = { "Qd5+" } },
  { id = "F-05", theme = "bishop forks king and rook", stm = "w", w = "Kg1 Rd1 Be2 Pa3 Pf2 Pg2 Ph2", b = "Kg8 Ra2 Ng6 Pa7 Pf6 Pg7 Ph7", bm = { "Bc4+" } },
  { id = "F-06", theme = "knight forks king and queen on d7", stm = "w", w = "Kg1 Qc2 Ra1 Re1 Ng4 Bc1 Pa2 Pb2 Pc3 Pf2 Pg2 Ph2", b = "Kg8 Qd7 Ra8 Rf8 Nc6 Bb7 Pa7 Pb6 Pf7 Pg6 Ph7", bm = { "Nf6+" } },
  { id = "F-07", theme = "pawn forks bishop and knight (e5)", stm = "w", w = "Kg1 Qd1 Ra1 Rf1 Nf3 Bc1 Pa2 Pb2 Pc2 Pd4 Pe4 Pf2 Pg2 Ph2", b = "Kg8 Qc7 Ra8 Rf8 Nf6 Bd6 Pa7 Pb7 Pc6 Pf7 Pg7 Ph7", bm = { "e5" } },
  { id = "F-08", theme = "knight forks queen and rook", stm = "w", w = "Kg1 Qd2 Ra1 Rf1 Nb5 Pa3 Pb2 Pf2 Pg2 Ph2", b = "Kg8 Qe6 Ra8 Rf8 Bd7 Pa7 Pb7 Pf7 Pg7 Ph7", bm = { "Nc7" } },
  { id = "F-09", theme = "knight forks king and queen, black", stm = "b", w = "Kg1 Qd2 Ra1 Rf1 Bc1 Nb1 Pa2 Pb2 Pc3 Pf2 Ph2", b = "Kg8 Qd8 Ra8 Rf8 Nd4 Bc8 Pa7 Pb7 Pf7 Pg7 Ph7", bm = { "Nf3+" } },
  { id = "F-10", theme = "knight forks king and rook on c2, black", stm = "b", w = "Ke1 Qf3 Ra1 Rh1 Bc1 Bf1 Nb1 Ng1 Pa2 Pb2 Pc3 Pd3 Pf2 Pg2 Ph2", b = "Ke8 Qd8 Ra8 Rh8 Nb4 Bc8 Bf8 Ng8 Pa7 Pb7 Pc7 Pd6 Pf7 Pg7 Ph7", bm = { "Nc2+" } },
  { id = "F-11", theme = "queen check forks king and bishop", stm = "w", w = "Kg1 Qd1 Ra1 Re1 Bc1 Be2 Nb1 Nd2 Pa2 Pb2 Pc3 Pd3 Pf2 Pg2 Ph2", b = "Ke8 Qc7 Ra8 Rh8 Nb8 Bc8 Bh4 Ng8 Pa7 Pb7 Pd6 Pe6 Pf7 Pg7 Ph7", bm = { "Qa4+" } },

  { id = "F-12", theme = "queen check forks king and rook on the long diagonal", stm = "w", w = "Kg1 Qe2 Pa2 Pb2 Pf2 Pg2 Ph2", b = "Kh8 Rb8 Pa7 Pf7 Pg6 Ph7", bm = { "Qe5+" } },

  -- pins and skewers ------------------------------------------------------
  { id = "P-01", theme = "rook skewers king and queen", stm = "w", w = "Kg1 Qc2 Ra1 Rf1 Pb2 Pf2 Pg2 Ph2", b = "Kd6 Qh6 Re8 Rg8 Pa7 Pf7 Pg7 Ph7", bm = { "Ra6+" } },
  { id = "P-02", theme = "pawn attacks a pinned knight", stm = "w", w = "Kg1 Qd1 Ra1 Rf1 Bb5 Bc1 Nf3 Nb1 Pa2 Pb2 Pc2 Pd4 Pf2 Pg2 Ph2", b = "Ke8 Qf6 Ra8 Rh8 Bc8 Bf8 Nc6 Ng8 Pa5 Pb7 Pc7 Pd6 Pe7 Pf7 Pg7 Ph7", bm = { "d5" } },
  { id = "P-03", theme = "bishop pins queen to king", stm = "w", w = "Kg1 Qe2 Ra1 Rd1 Be3 Nf3 Pa2 Pb2 Pc3 Pf2 Pg2 Ph2", b = "Kh8 Qf6 Ra8 Rf8 Bd7 Na6 Pa7 Pb7 Pc7 Pf7 Pg6 Ph7", bm = { "Bd4" } },
  { id = "P-04", theme = "bishop skewers king and rook", stm = "w", w = "Kg2 Rc1 Be3 Pa3 Pb2 Pf3 Pg4 Ph3", b = "Kf6 Rh8 Nb6 Pa6 Pb7 Pf7 Pg6 Ph5", bm = { "Bd4+" } },
  { id = "P-05", theme = "pawn attacks a knight pinned on the e-file", stm = "w", w = "Kg1 Qd1 Ra1 Re1 Nc3 Bc1 Bf1 Pa2 Pb2 Pc2 Pf2 Pg2 Ph2", b = "Ke8 Qd8 Ra8 Rh8 Ne5 Bc8 Ng8 Pa7 Pb7 Pc7 Pd6 Pf7 Pg7 Ph7", bm = { "f4" } },
  { id = "P-06", theme = "bishop pins queen to king", stm = "w", w = "Kg1 Qd1 Ra1 Re1 Bf1 Bc1 Nc3 Nf3 Pa2 Pb2 Pc2 Pd4 Pe4 Pf2 Pg2 Ph2", b = "Ke8 Qd7 Ra8 Rh8 Bc8 Bf8 Nf6 Ng8 Pa7 Pb7 Pc5 Pe6 Pf7 Pg7 Ph7", bm = { "Bb5" } },
  { id = "P-07", theme = "queen skewers king and rook on the long diagonal", stm = "w", w = "Kh2 Qf1 Pa3 Pb4 Pf2 Pg3", b = "Kd5 Ra8 Pa6 Pb6 Pf6 Pg6", bm = { "Qg2+", "Qh1+" } },
  { id = "P-09", theme = "pawn attacks a rook pinned on the long diagonal", stm = "w", w = "Kg1 Bb2 Pa2 Pb3 Pf2 Pg2 Ph5", b = "Kh8 Rg7 Pa7 Pb7 Ph7", bm = { "h6" } },

  { id = "P-10", theme = "rook skewers king and queen on the back rank", stm = "w", w = "Kg1 Qc2 Ra1 Pb2 Pf2 Pg2 Ph3", b = "Kd8 Qh8 Re5 Pb6 Pc5 Pf7 Pg6 Ph7", bm = { "Ra8+" } },

  -- discovered attacks --------------------------------------------------------
  { id = "D-01", theme = "double check, then mate (Nxc5+ only wins the queen)", stm = "w", w = "Kg1 Qd1 Ra1 Re1 Ne4 Bc1 Pa2 Pb2 Pc2 Pf2 Pg2 Ph2", b = "Ke8 Qc5 Ra8 Rh8 Bc8 Ng8 Pa7 Pb7 Pc7 Pd7 Pf7 Pg7 Ph7", bm = { "Nf6+", "Nd6+" } },
  { id = "D-02", theme = "bishop sacrifice on h7 uncovers the queen", stm = "w", w = "Kg1 Qd1 Ra1 Rf1 Bd3 Nf3 Pa2 Pb2 Pc2 Pf2 Pg2 Ph2", b = "Kg8 Qd8 Ra8 Rf8 Bc8 Ne8 Pa7 Pb7 Pc7 Pe6 Pf7 Pg7 Ph7", bm = { "Bxh7+" } },
  { id = "D-03", theme = "bishop captures the queen with discovered check", stm = "w", w = "Kg1 Qd1 Ra1 Re1 Be4 Nf3 Pa2 Pb2 Pc2 Pf2 Pg2 Ph2", b = "Ke8 Qb7 Ra8 Rh8 Bc8 Ng8 Pa7 Pc7 Pd7 Pf7 Pg7 Ph7", bm = { "Bxb7+" } },

  -- removing the defender, sacrifices -----------------------------------------
  { id = "R-01", theme = "capture the knight that guards h7", stm = "w", w = "Kg1 Qh5 Ra1 Rf1 Bg5 Bd3 Pa2 Pb2 Pc2 Pf2 Pg2 Ph2", b = "Kg8 Qd8 Ra8 Rf8 Nf6 Bc8 Pa7 Pb7 Pc7 Pe6 Pf7 Pg7 Ph7", bm = { "Bxf6" } },

  -- promotion and endgames ------------------------------------------------------
  { id = "PR-01", theme = "pawn breakthrough with three against three", stm = "w", w = "Kg1 Pa5 Pb5 Pc5", b = "Kg8 Pa7 Pb7 Pc7", bm = { "b6" } },
  { id = "PR-02", theme = "rook endgame: Rh8 and the skewer on the 7th", stm = "w", w = "Kg3 Ra8 Pa7", b = "Kf7 Ra2", bm = { "Rh8" } },
  { id = "E-01", theme = "KPK defence: only Ke8 draws", stm = "b", w = "Kd5 Pe6", b = "Ke7", bm = { "Ke8" } },

  -- colour-mirrored twins -------------------------------------------------------
  { id = "M1-01b", flip = "M1-01" },
  { id = "M1-03b", flip = "M1-03" },
  { id = "M1-04b", flip = "M1-04" },
  { id = "M1-07b", flip = "M1-07" },
  { id = "M1-08b", flip = "M1-08" },
  { id = "M1-09b", flip = "M1-09" },
  { id = "M1-11b", flip = "M1-11" },
  { id = "M1-13b", flip = "M1-13" },
  { id = "M1-15b", flip = "M1-15" },
  { id = "M1-17b", flip = "M1-17" },
  { id = "M1-19b", flip = "M1-19" },
  { id = "M1-21b", flip = "M1-21" },
  { id = "M2-01b", flip = "M2-01" },
  { id = "M2-02b", flip = "M2-02" },
  { id = "M2-03b", flip = "M2-03" },
  { id = "M2-05b", flip = "M2-05" },
  { id = "M2-06b", flip = "M2-06" },
  { id = "M3-01b", flip = "M3-01" },
  { id = "M4-01b", flip = "M4-01" },
  { id = "F-01b", flip = "F-01" },
  { id = "F-02b", flip = "F-02" },
  { id = "F-04b", flip = "F-04" },
  { id = "F-05b", flip = "F-05" },
  { id = "F-06b", flip = "F-06" },
  { id = "F-07b", flip = "F-07" },
  { id = "F-08b", flip = "F-08" },
  { id = "P-01b", flip = "P-01" },
  { id = "P-03b", flip = "P-03" },
  { id = "P-04b", flip = "P-04" },
  { id = "P-06b", flip = "P-06" },
  { id = "P-07b", flip = "P-07" },
  { id = "D-01b", flip = "D-01" },
  { id = "D-02b", flip = "D-02" },
  { id = "D-03b", flip = "D-03" },
  { id = "PR-01b", flip = "PR-01" },
  { id = "PR-02b", flip = "PR-02" },
  { id = "E-01b", flip = "E-01" },
  { id = "M2-08b", flip = "M2-08" },
  { id = "F-12b", flip = "F-12" },
  { id = "P-10b", flip = "P-10" },
}
