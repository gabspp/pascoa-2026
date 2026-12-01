-- ============================================================
-- Santo Favo — Natal 2026 — Atualização 3 (01/12)
-- Fotos quadradas nos cards da loja; a foto vertical inteira aparece ao abrir o produto.
-- Só mexe em imagem_url e na chave "foto" do config. Pode rodar mais de uma vez.
-- ============================================================

BEGIN;

UPDATE produtos p SET
  imagem_url = v.quadrado,
  config     = COALESCE(p.config, '{}'::jsonb) || jsonb_build_object('foto', v.foto)
FROM (VALUES
  ('Caixa com 3 pães de mel',                         'img/natal/quadrado/caixa_3.jpg',               'img/natal/card/caixa_3.jpg'),
  ('Caixa com 6 pães de mel',                         'img/natal/quadrado/caixa_6_adesivo.jpg',       'img/natal/card/caixa_6_adesivo.jpg'),
  ('Caixa com 9 pães de mel',                         'img/natal/quadrado/caixa_9.jpg',               'img/natal/card/caixa_9.jpg'),
  ('Caixa com 15 pães de mel',                        'img/natal/quadrado/caixa_15.jpg',              'img/natal/card/caixa_15.jpg'),
  ('Bolo de chocolate',                               'img/natal/quadrado/bolo_chocolate.jpg',        'img/natal/card/bolo_chocolate.jpg'),
  ('Bolo de pão de mel',                              'img/natal/quadrado/bolo_pao_de_mel.jpg',       'img/natal/card/bolo_pao_de_mel.jpg'),
  ('Pavê de rabanada',                                'img/natal/quadrado/pave_rabanada.jpg',         'img/natal/card/pave_rabanada.jpg'),
  ('Pavê de cupuaçu e castanha-do-pará',              'img/natal/quadrado/pave_cupuacu_castanha.jpg', 'img/natal/card/pave_cupuacu_castanha.jpg'),
  ('Pão de mel de travessa',                          'img/natal/quadrado/pao_de_mel_travessa.jpg',   'img/natal/card/pao_de_mel_travessa.jpg'),
  ('Pão de mel damasco',                              'img/natal/quadrado/pao_de_mel_damasco.jpg',    'img/natal/card/pao_de_mel_damasco.jpg'),
  ('Barrinha',                                        'img/natal/quadrado/barrinhas.jpg',             'img/natal/card/barrinhas.jpg'),
  ('Barra de chocolate recheada de caramelo salgado', 'img/natal/quadrado/barra_caramelo.jpg',        'img/barra_caramelo.jpg'),
  ('Crocante de pão de mel',                          'img/natal/quadrado/barra.jpg',                 'img/barra.jpg')
) AS v(nome, quadrado, foto)
WHERE p.campanha = 'natal-2026' AND p.nome = v.nome;

COMMIT;
