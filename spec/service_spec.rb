# frozen_string_literal: true

require 'spec_helper'

RSpec.describe ConsentKit::Service do
  describe 'defaults' do
    let(:svc) { described_class.new(name: :foo, category: :analytics) }

    it 'scope defaults to :global' do
      expect(svc.scope).to eq(:global)
    end

    it 'legal_basis defaults to :consent' do
      expect(svc.legal_basis).to eq(:consent)
    end

    it 'contacts defaults to []' do
      expect(svc.contacts).to eq([])
    end

    it 'resource_type defaults to :script' do
      expect(svc.resource_type).to eq(:script)
    end
  end

  describe '#necessary?' do
    it 'true when category is :necessary' do
      svc = described_class.new(name: :s, category: :necessary)
      expect(svc.necessary?).to be true
    end

    it 'true when legal_basis is :contract' do
      svc = described_class.new(name: :s, category: :analytics, legal_basis: :contract)
      expect(svc.necessary?).to be true
    end

    it 'false otherwise' do
      svc = described_class.new(name: :s, category: :analytics)
      expect(svc.necessary?).to be false
    end
  end

  describe '#matches_path?' do
    it 'true for :global scope' do
      svc = described_class.new(name: :s, category: :a, scope: :global)
      expect(svc.matches_path?('/anything')).to be true
    end

    it 'true for :on_demand scope (rendered check happens elsewhere)' do
      svc = described_class.new(name: :s, category: :a, scope: :on_demand)
      expect(svc.matches_path?('/anything')).to be true
    end

    it 'matches exact path patterns' do
      svc = described_class.new(name: :s, category: :a, scope: { paths: ['/contact'] })
      expect(svc.matches_path?('/contact')).to be true
      expect(svc.matches_path?('/contact/foo')).to be false
    end

    it 'matches wildcard prefix patterns' do
      svc = described_class.new(name: :s, category: :a, scope: { paths: ['/blog/*'] })
      expect(svc.matches_path?('/blog')).to be true
      expect(svc.matches_path?('/blog/post')).to be true
      expect(svc.matches_path?('/other')).to be false
    end

    it 'matches in-pattern wildcards' do
      svc = described_class.new(name: :s, category: :a, scope: { paths: ['/users/*/edit'] })
      expect(svc.matches_path?('/users/42/edit')).to be true
      expect(svc.matches_path?('/users/42')).to be false
    end

    it 'in-pattern wildcards do not cross segment boundaries' do
      svc = described_class.new(name: :s, category: :a, scope: { paths: ['/users/*/edit'] })
      expect(svc.matches_path?('/users/42/profile/edit')).to be false
      expect(svc.matches_path?('/users//edit')).to be true
    end

    it 'trailing /* still crosses segment boundaries (prefix match)' do
      svc = described_class.new(name: :s, category: :a, scope: { paths: ['/admin/*'] })
      expect(svc.matches_path?('/admin')).to be true
      expect(svc.matches_path?('/admin/users')).to be true
      expect(svc.matches_path?('/admin/users/42/edit')).to be true
    end
  end
end
