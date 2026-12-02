-- Natal 2026 — atualização 6 (02/12): pão de mel de damasco a R$ 12 fixo, sem desconto por quantidade
-- (também não conta para o desconto dos outros sabores; nas caixas entra a R$ 12)
UPDATE produtos SET preco = 12, is_especial_mes = TRUE
WHERE campanha = 'natal-2026' AND nome = 'Pão de mel damasco';
