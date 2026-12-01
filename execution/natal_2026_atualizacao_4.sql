-- Natal 2026 — atualização 4 (01/12): fotos de Natal da barra recheada e do crocante
-- Só troca as fotos; não mexe em preço, nome, ativo ou estoque.
UPDATE produtos p SET imagem_url = v.quadrado,
  config = COALESCE(p.config,'{}'::jsonb) || jsonb_build_object('foto', v.foto)
FROM (VALUES
  ('Barra de chocolate recheada de caramelo salgado', 'img/natal/quadrado/barra_caramelo.jpg', 'img/natal/card/barra_caramelo.jpg'),
  ('Crocante de pão de mel',                          'img/natal/quadrado/crocante.jpg',       'img/natal/card/crocante.jpg')
) AS v(nome, quadrado, foto)
WHERE p.campanha = 'natal-2026' AND p.nome = v.nome;
